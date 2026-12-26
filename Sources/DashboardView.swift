import SwiftUI

/// X1EControlBar v1.8.0 现代化控制面板主视图（深空暗黑圆角独立悬浮窗，融合实时网速、四扬声器音效与 AI 降噪麦控制台）
struct DashboardView: View {
    @ObservedObject var store: TelemetryStore
    var useScrollView: Bool = true
    var defaultExpandDiagnostics: Bool = true
    var useDarkCardStyle: Bool = false
    var maxScrollHeight: CGFloat = 700

    @State private var showDiagnosticsCard: Bool = true
    @State private var showAdvancedTuning: Bool = false
    @State private var captureMinutes: Int = 5

    private static let cpuModeOptions: [(tag: Int, title: String)] = [
        (-3, "gov=3（默认三簇动态超频）"),
        (-1, "gov=1（全局闲时降频）"),
        (998400, "定频 1.00 GHz（极端静音）"),
        (1670400, "定频 1.67 GHz（安静办公）"),
        (2515200, "定频 2.52 GHz（均衡性能）"),
        (3417600, "定频 3.42 GHz（全速输出）")
    ]

    private static let thermalLimitOptions: [Int] = [75, 80, 85, 95]

    init(
        store: TelemetryStore,
        useScrollView: Bool = true,
        defaultExpandDiagnostics: Bool = true,
        useDarkCardStyle: Bool = false,
        maxScrollHeight: CGFloat = 700
    ) {
        self.store = store
        self.useScrollView = useScrollView
        self.defaultExpandDiagnostics = defaultExpandDiagnostics
        self.useDarkCardStyle = useDarkCardStyle
        self.maxScrollHeight = maxScrollHeight
        self._showDiagnosticsCard = State(initialValue: defaultExpandDiagnostics)
    }

    var body: some View {
        let content = VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)

            // 顶部分段切换：电源与散热 | 仿 SoundSource 音效工坊
            Picker("面板", selection: $store.selectedTab) {
                ForEach(ControlBarTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider().opacity(0.5)

            if useScrollView {
                ScrollView(.vertical, showsIndicators: false) {
                    cardsStack
                }
                .frame(maxHeight: maxScrollHeight)
            } else {
                cardsStack
            }

            Divider().opacity(0.5)

            footerBar
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .frame(width: 404)
        .background {
            if useDarkCardStyle || !useScrollView {
                LinearGradient(
                    colors: [Color(red: 0.12, green: 0.13, blue: 0.16), Color(red: 0.09, green: 0.10, blue: 0.13)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                Rectangle().fill(.ultraThinMaterial)
            }
        }

        if useDarkCardStyle {
            content
                .environment(\.colorScheme, .dark)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
        } else {
            content
        }
    }

    private var cardsStack: some View {
        VStack(spacing: 10) {
            if let errorMsg = store.lastErrorMessage, !errorMsg.isEmpty {
                errorBanner(message: errorMsg)
            }

            if store.selectedTab == .audio {
                AudioStudioView(store: store)
            } else {
                audioQuickBar
                strategyControlStrip
                PowerCurveView(store: store)
                thermalControlCard
                batteryControlCard
                networkSpeedCard
                diagnosticsAndCaptureCard
                advancedDrawerCard
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    /// 电源页顶部极简 1 行音麦双态快捷条：左半直达四扬声器，右半直达 AI 降噪麦并实时显示闭麦态
    private var audioQuickBar: some View {
        let cfg = store.audio.config
        let micDev = store.audio.micDevice
        let micBadgeText: String = {
            if cfg.micMute { return "已闭麦" }
            if micDev.isNoiseReducedSelected { return cfg.micNsEnable ? "AI 降噪" : "降噪(直通)" }
            if micDev.isRawSelected { return "原始麦" }
            return "麦克风"
        }()
        let micTint: Color = cfg.micMute ? .red : (micDev.isNoiseReducedSelected ? .green : .secondary)

        return HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    store.selectedAudioSubTab = .speaker
                    store.selectedTab = .audio
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: cfg.bypass ? "speaker.slash.fill" : "hifispeaker.2.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(cfg.bypass ? Color.secondary : Color.accentColor)
                    Text(cfg.bypass ? "扬声器直通" : cfg.activePreset.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7.5)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    store.selectedAudioSubTab = .mic
                    store.selectedTab = .audio
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: cfg.micMute ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(micTint)
                    Text(micBadgeText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(cfg.micMute ? .red : .primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7.5)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(cfg.micMute ? Color.red.opacity(0.14) : Color.primary.opacity(0.045)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(cfg.micMute ? Color.red.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 顶栏

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "cpu.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.16, green: 0.56, blue: 0.96), Color(red: 0.20, green: 0.78, blue: 0.85)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text("Yoga Slim 7x 控制台")
                        .font(.system(size: 13.5, weight: .bold))
                    Text("v1.8")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    if store.isDemoMode {
                        Text("DEMO")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                    }
                }
                Text(headerSubtitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            // 切换置顶 / 弹出悬浮窗
            Button {
                if useDarkCardStyle {
                    store.actionDelegate?.handleToggleAlwaysOnTop()
                } else {
                    store.actionDelegate?.handleToggleDetachedWindow()
                }
            } label: {
                let isPinned = useDarkCardStyle ? store.isAlwaysOnTop : store.isDetachedWindowOpen
                let iconName = useDarkCardStyle
                    ? (store.isAlwaysOnTop ? "pin.fill" : "pin.slash")
                    : (store.isDetachedWindowOpen ? "pin.fill" : "macwindow.on.rectangle")
                Image(systemName: iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isPinned ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                    )
            }
            .buttonStyle(.plain)
            .help(useDarkCardStyle ? (store.isAlwaysOnTop ? "取消窗口置顶" : "置顶显示悬浮窗") : "打开独立悬浮窗实时盯盘")

            // 立即刷新
            Button {
                store.actionDelegate?.handleManualRefresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
            }
            .buttonStyle(.plain)
            .help("立即刷新全部遥测数据")

            // 独立悬浮窗模式下提供精致收起按钮（无原生标题栏遮挡）
            if useDarkCardStyle {
                Button {
                    store.actionDelegate?.handleToggleDetachedWindow()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help("收起悬浮窗（点击菜单栏图标可随时再打开）")
            }
        }
    }

    private var headerSubtitle: String {
        switch store.strategy {
        case .nativeSmart:
            return "原生节能 · \(store.policyStatus.isEmpty ? "gov=3 最低 710.4 MHz" : store.policyStatus)"
        case .autoQuiet:
            return "静音自适应 · \(store.autoStage.rawValue)"
        case .monitorOnly:
            return "仅监控模式 · 不主动写入 CPU/GPU 调频"
        case .manual:
            return "手动控制 · \(store.matchedProfile?.shortTitle ?? "自定义调频参数")"
        }
    }

    // MARK: - 统一调控策略条（原生节能 / 静音自适应 / 仅监控 / 手动）

    private var strategyControlStrip: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                ForEach(ControlStrategy.allCases) { item in
                    let isSelected = (store.strategy == item)
                    Button {
                        store.actionDelegate?.handleSelectStrategy(item)
                    } label: {
                        Text(item.shortTitle)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.03))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(item.description)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: strategySymbol(store.strategy))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(strategyTint(store.strategy))
                Text(strategyFooterNote)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)

                if store.strategy == .nativeSmart && store.thermal.cpufreqGov != 3 {
                    Button {
                        store.actionDelegate?.handleRestoreNativeGov()
                    } label: {
                        Text("恢复 gov=3")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.orange.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                    .help("将 CPU 调度器恢复为内核默认动态调频 gov=3（闲时最低 710.4 MHz）")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private var strategyFooterNote: String {
        switch store.strategy {
        case .nativeSmart:
            if store.thermal.cpufreqGov == 3 {
                let status = store.policyStatus.isEmpty ? "内核动态调频" : store.policyStatus
                return "\(status) · 闲时可降至 710.4 MHz"
            }
            return "当前 gov=\(store.thermal.cpufreqGov)，建议恢复 gov=3 以启用完整节能"
        case .autoQuiet:
            return "三挡自动调频 + 唤醒自愈 · 电池限充与 EC 均独立可用"
        case .monitorOnly:
            return "只读监控不改写调频 · 仍可手动操作电池限充与速冷"
        case .manual:
            return "已启用手动调校 · 可选用下方预设或高级参数"
        }
    }

    private func strategySymbol(_ s: ControlStrategy) -> String {
        switch s {
        case .nativeSmart: return "leaf.arrow.circlepath"
        case .autoQuiet: return "sparkles"
        case .monitorOnly: return "eye.fill"
        case .manual: return "slider.horizontal.3"
        }
    }

    private func strategyTint(_ s: ControlStrategy) -> Color {
        switch s {
        case .nativeSmart: return .teal
        case .autoQuiet: return .blue
        case .monitorOnly: return .secondary
        case .manual: return .orange
        }
    }

    // MARK: - 散热与 EC63-quiet55 协同控制卡片（全模式常驻可见）

    private var thermalControlCard: some View {
        let t = store.thermal
        let hasEcSysctl = (t.ecModeRaw >= 0)
        let currentEcMode = EcFanMode(rawValue: Int32(t.ecModeRaw))
        let showProfileGrid = (store.strategy == .manual || store.strategy == .autoQuiet)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("散热与 EC63-quiet55 协同温控", systemImage: "fanblades.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let mode = currentEcMode {
                    Text("EC \(mode.shortLabel)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ecModeColor(mode))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(ecModeColor(mode).opacity(0.14)))
                }
            }

            // 双核心状态指标块：风扇转速 + 温度
            HStack(spacing: 8) {
                fanStatusBox(t: t, mode: currentEcMode)
                tempStatusBox(t: t)
            }

            // ❄️ 一键速冷至静音停转（全模式可用）
            quickCoolButton(hasEcSysctl: hasEcSysctl, t: t)

            // 情景预设 2x2 网格（在静音自适应或手动策略下展开，保持原生节能/仅监控视图精简）
            if showProfileGrid {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(ThermalProfilePreset.allCases) { profile in
                        let isActive = (store.matchedProfile == profile)
                        Button {
                            store.actionDelegate?.handleSelectThermalProfile(profile)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: profile.symbolName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(profile.shortTitle)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Text(profile.cardSubtitle)
                                        .font(.system(size: 9.5, weight: .regular))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isActive ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isActive ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.06), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // EC 曲线三段切换 + 高温自动联动开关
            VStack(spacing: 7) {
                HStack(spacing: 5) {
                    ForEach(EcFanMode.allCases) { mode in
                        let isSelected = (currentEcMode == mode)
                        Button {
                            store.actionDelegate?.handleSelectEcFanMode(mode)
                        } label: {
                            Text(mode.shortLabel)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? ecModeColor(mode) : (hasEcSysctl ? Color.secondary : Color.secondary.opacity(0.45)))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isSelected ? ecModeColor(mode).opacity(0.15) : Color.primary.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(isSelected ? ecModeColor(mode).opacity(0.55) : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!hasEcSysctl)
                    }
                }

                if store.strategy == .autoQuiet {
                    HStack {
                        Label("高温自动联动 EC 增风", systemImage: "flame")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { store.autoEcThermalAssistEnabled },
                            set: { _ in store.actionDelegate?.handleToggleAutoEcAssist() }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .disabled(!hasEcSysctl)
                    }
                    .help("SoC ≥ 82°C（非 S0）或主板 ec0 ≥ 58°C 持续 3 秒时自动借调 0x15 强风压温，凉后自动回 0x11 静音")
                }
            }
        }
        .padding(12)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func fanStatusBox(t: ThermalTelemetry, mode: EcFanMode?) -> some View {
        let rpmText = t.ecFanRpm >= 0 ? "\(t.ecFanRpm)" : "--"
        let subText: String
        let accent: Color

        switch store.ecBoostOverlay {
        case .manualQuickCool:
            let left = max(0, store.ecBoostMaxSec - store.ecBoostElapsedSec)
            subText = "❄️ 速冷中 · 剩 \(left)s"
            accent = .cyan
        case .autoThermalAssist:
            subText = "⚡ 高温借调 0x15"
            accent = .orange
        case .none:
            if t.ecFanRpm < 0 {
                subText = "未接入 EC 接口"
                accent = .secondary
            } else {
                subText = EcFanMode.fanLevelSummary(mode: mode, rpm: t.ecFanRpm, ecTempC: t.ecTempC)
                accent = t.ecFanRpm == 0 ? .green : .blue
            }
        }

        return VStack(alignment: .leading, spacing: 3) {
            Text("风扇转速")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(rpmText)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                Text("RPM")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Text(subText)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func tempStatusBox(t: ThermalTelemetry) -> some View {
        let socText = t.tsensValid ? String(format: "%.1f", t.maxTempC) : "--"
        let ecText = t.ecTempC >= 0 ? "板温 \(t.ecTempC)°C" : "板温 --"
        let tempTint: Color = {
            guard t.tsensValid else { return .secondary }
            if t.maxTempC >= 80 { return .red }
            if t.maxTempC >= 65 { return .orange }
            return .primary
        }()

        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("SoC 最高温")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ecText)
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(t.ecTempC >= 55 ? .orange : .secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(socText)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tempTint)
                Text("°C")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Text(t.tsensValid
                 ? String(format: "c0 %.0f° · c1 %.0f° · c2 %.0f° · G %.0f°", t.c0TempC, t.c1TempC, t.c2TempC, t.gpuTempC)
                 : "温度传感器暂不可用")
                .font(.system(size: 9.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private func quickCoolButton(hasEcSysctl: Bool, t: ThermalTelemetry) -> some View {
        let isCooling = (store.ecBoostOverlay == .manualQuickCool)
        let isAlreadySilentCool = (store.ecBoostOverlay == .none && t.ecFanRpm == 0 && t.ecTempC >= 0 && t.ecTempC <= 45)
        let leftSec = max(0, store.ecBoostMaxSec - store.ecBoostElapsedSec)
        let progress = store.ecBoostMaxSec > 0 ? min(1.0, Double(store.ecBoostElapsedSec) / Double(store.ecBoostMaxSec)) : 0

        let title: String
        if isCooling {
            title = "停止速冷并切回静音（已吹 \(store.ecBoostElapsedSec)s · 剩 \(leftSec)s）"
        } else if store.ecBoostOverlay == .autoThermalAssist {
            title = "转为手动一键速冷（当前高温自动增风中）"
        } else if isAlreadySilentCool {
            title = "已达 0 RPM 零噪停转（板温 ≤ 45°C）"
        } else {
            title = "一键速冷至静音停转（吹至 ≤45°C 自动回 0x11）"
        }

        return Button {
            store.actionDelegate?.handleToggleQuickCool()
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: isCooling ? "stop.circle.fill" : "snowflake")
                        .font(.system(size: 12, weight: .semibold))
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isCooling ? Color.white : (hasEcSysctl && !isAlreadySilentCool ? Color.cyan : Color.secondary))

                if isCooling {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.25))
                            Capsule().fill(Color.white).frame(width: geo.size.width * CGFloat(progress))
                        }
                    }
                    .frame(height: 3)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isCooling ? Color.cyan : Color.cyan.opacity(hasEcSysctl && !isAlreadySilentCool ? 0.12 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.cyan.opacity(isCooling ? 0.9 : (hasEcSysctl ? 0.35 : 0.1)), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!hasEcSysctl || isAlreadySilentCool)
    }

    // MARK: - 电池与 PMIC 硬件限充卡片（全模式解耦可用）

    private var batteryControlCard: some View {
        let b = store.battery
        let battColor: Color = {
            if b.isLimited && b.shipLimitHeld { return .blue }
            if b.isCharging { return .green }
            if b.percent <= 20 { return .red }
            return .green
        }()

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Label("电池与 PMIC 硬件限充", systemImage: b.isCharging ? "battery.100percent.bolt" : "battery.75percent")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Text(b.limitSyncLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(b.isLimited ? .blue : .secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(b.percent)%")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)

                    Text(b.stateLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(battColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(battColor.opacity(0.14)))

                    Spacer()

                    let powerText = formatSignedWatts(b.powerWatts)
                    let curText = formatSignedMa(b.instantAmperageMa)
                    Text("\(curText) · \(powerText)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                GeometryReader { geo in
                    let pctRatio = CGFloat(min(100, max(0, b.percent))) / 100.0
                    let limitRatio = CGFloat(min(100, max(50, b.limitStopSoc))) / 100.0
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                        Capsule()
                            .fill(battColor.gradient)
                            .frame(width: max(4, geo.size.width * pctRatio))
                        if b.isLimited {
                            Rectangle()
                                .fill(Color.primary.opacity(0.75))
                                .frame(width: 2, height: 10)
                                .offset(x: max(0, min(geo.size.width - 2, geo.size.width * limitRatio - 1)))
                        }
                    }
                }
                .frame(height: 7)

                let adapterDesc = b.externalConnected ? "\(b.adapterWatts)W PD" : "未接电源"
                let voltDesc = String(format: "%.2fV", Double(b.voltageMv) / 1000.0)
                let tempDesc = String(format: "%.1f°C", b.batteryTempC)
                Text("\(adapterDesc) · \(voltDesc) · \(tempDesc) · 健康 \(b.healthPercent)% · 循环 \(b.cycleCount)次")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                ForEach(BatteryLimitPreset.allCases) { preset in
                    let isSelected = (b.limitStopSoc == preset.rawValue)
                    Button {
                        store.actionDelegate?.handleSelectBatteryPreset(preset)
                    } label: {
                        VStack(spacing: 1) {
                            Text(preset.shortTitle)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .monospacedDigit()
                            Text(preset.subtitle)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(isSelected ? Color.accentColor.opacity(0.9) : Color.secondary)
                        }
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.06), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isApplyingBatteryLimit)
                }
            }

            if store.isApplyingBatteryLimit {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在下发 PMIC 限充阈值并校验防覆写…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    // MARK: - 折叠抽屉 1：硬件诊断（PSCI / DDR）与 30 列 CSV 功耗录制

    private var diagnosticsAndCaptureCard: some View {
        let t = store.thermal
        return DisclosureGroup(isExpanded: $showDiagnosticsCard) {
            VStack(alignment: .leading, spacing: 9) {
                Divider().opacity(0.4).padding(.top, 4)

                // PSCI 空闲态行
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PSCI 空闲态")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text(t.idle.state)
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            Text(t.idle.status)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(t.idle.status == "已启用" ? .green : (t.idle.status == "已回退" ? .orange : .secondary))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill((t.idle.status == "已启用" ? Color.green : Color.secondary).opacity(0.14)))
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("调用计数")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("成功 \(t.idle.ok) · 错误 \(t.idle.errors)")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.035)))
                .help("machdep.x1e_idle：启动时选定的空闲请求状态，调用成功计数不直接等同硬件驻留时间")

                // DDR / LLCC 带宽请求行
                if !t.memoryRequests.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("DDR / LLCC 带宽请求 (memlat)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(t.memoryRequests)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.035)))
                }

                // 30 列 CSV 功耗采样录制
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("30 列 CSV 功耗录制（严格记录真新帧）")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.isRecordingCapture {
                            HStack(spacing: 4) {
                                Circle().fill(Color.red).frame(width: 6, height: 6)
                                Text("剩 \(store.captureRemainingSec)s")
                                    .font(.system(size: 10, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(.red)
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            ForEach([3, 5, 10], id: \.self) { m in
                                let selected = (captureMinutes == m)
                                Button {
                                    captureMinutes = m
                                } label: {
                                    Text("\(m)分")
                                        .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04))
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isRecordingCapture)
                            }
                        }

                        Spacer()

                        Button {
                            store.actionDelegate?.handleToggleCapturePower(minutes: captureMinutes)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: store.isRecordingCapture ? "stop.fill" : "record.circle")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(store.isRecordingCapture ? "结束并保存" : "采集 CSV")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(store.isRecordingCapture ? Color.white : Color.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(store.isRecordingCapture ? Color.red : Color.accentColor.opacity(0.15))
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if !store.captureStatus.isEmpty {
                        Text(store.captureStatus)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 6) {
                Label("硬件诊断与 CSV 功耗录制", systemImage: "waveform.path.ecg")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if store.isRecordingCapture {
                    HStack(spacing: 4) {
                        Circle().fill(Color.red).frame(width: 5, height: 5)
                        Text("录制中 \(store.captureRemainingSec)s")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.red)
                    }
                } else if t.idle.isAvailable {
                    Text("PSCI \(t.idle.state) · \(t.idle.status)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    // MARK: - 实时网络速率与开机累计流量卡片（零子进程原生采集）

    private var networkSpeedCard: some View {
        let n = store.network
        let rxParts = NetworkSpeedFormatter.splitDetailedRate(n.rxBytesPerSec)
        let txParts = NetworkSpeedFormatter.splitDetailedRate(n.txBytesPerSec)
        let ifaceName = n.isConnected ? (n.activeInterface.isEmpty ? "物理网卡" : n.activeInterface) : "无连接"

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Label("实时网络速率", systemImage: "network")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 4) {
                    Circle()
                        .fill(n.isConnected ? Color.green : Color.secondary.opacity(0.6))
                        .frame(width: 5.5, height: 5.5)
                    Text(ifaceName)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(n.isConnected ? Color.primary : Color.secondary)
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill((n.isConnected ? Color.green : Color.secondary).opacity(0.14))
                )

                Button {
                    store.actionDelegate?.handleToggleShowNetSpeedInMenuBar()
                } label: {
                    Text(store.showNetSpeedInMenuBar ? "菜单栏已显" : "菜单栏已隐")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(store.showNetSpeedInMenuBar ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill((store.showNetSpeedInMenuBar ? Color.accentColor : Color.primary).opacity(store.showNetSpeedInMenuBar ? 0.16 : 0.06))
                        )
                }
                .buttonStyle(.plain)
                .help("一键开启或隐藏菜单栏右侧双行实时网速（样式 A）")
            }

            HStack(spacing: 8) {
                let downTint = Color(red: 0.243, green: 0.667, blue: 1.000)
                let upTint = Color(red: 0.922, green: 0.533, blue: 1.000)

                // 下行速率与开机累计接收（与菜单栏蔚蓝 #3EAAFF 同色系）
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(downTint)
                        Text("实时下行")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(rxParts.value)
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(downTint)
                        Text(rxParts.unit)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text("开机接收 \(NetworkSpeedFormatter.totalBytes(n.totalRxBytes))")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))

                // 上行速率与开机累计发送（与菜单栏粉紫 #EB88FF 同色系）
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(upTint)
                        Text("实时上行")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(txParts.value)
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(upTint)
                        Text(txParts.unit)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text("开机发送 \(NetworkSpeedFormatter.totalBytes(n.totalTxBytes))")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
            }
        }
        .padding(12)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    // MARK: - 折叠抽屉 2：高级内核调试与偏好设置

    private var advancedDrawerCard: some View {
        DisclosureGroup(isExpanded: $showAdvancedTuning) {
            VStack(alignment: .leading, spacing: 9) {
                Divider().opacity(0.4).padding(.top, 4)

                tuningToggleRow(
                    title: "[实验] 开启 GPU Slumber 空闲休眠",
                    isOn: store.thermal.gpuSlumberMode > 0
                ) { store.actionDelegate?.handleToggleGpuSlumber() }

                tuningToggleRow(
                    title: "关闭键鼠瞬时 Boost (input_boost=0)",
                    isOn: store.thermal.inputBoost == 0
                ) { store.actionDelegate?.handleToggleInputBoostOff() }

                tuningToggleRow(
                    title: "关闭 DDR 带宽强制下限 (ddr_bw_floor=0)",
                    isOn: store.thermal.ddrBwFloor == 0
                ) { store.actionDelegate?.handleToggleDdrFloorOff() }

                HStack {
                    Text("CPU 调度 / 定频")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { currentCpuModeTag() },
                        set: { store.actionDelegate?.handleSelectCpuMode(tag: $0) }
                    )) {
                        ForEach(Self.cpuModeOptions, id: \.tag) { opt in
                            Text(opt.title).tag(opt.tag)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 195)
                }

                HStack {
                    Text("SoC 软温控墙")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(Self.thermalLimitOptions, id: \.self) { temp in
                            let selected = (store.thermal.thermalLimitC == temp)
                            Button {
                                store.actionDelegate?.handleSelectThermalLimitC(temp)
                            } label: {
                                Text("\(temp)°C")
                                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider().opacity(0.4)

                HStack {
                    Text("菜单栏显示样式")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { store.displayStyle },
                        set: { store.actionDelegate?.handleSelectDisplayStyle($0) }
                    )) {
                        ForEach(StatusBarDisplayStyle.allCases) { style in
                            Text(style.shortTitle).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 150)
                }

                tuningToggleRow(
                    title: "菜单栏显示实时网速（样式 A 双行）",
                    isOn: store.showNetSpeedInMenuBar
                ) { store.actionDelegate?.handleToggleShowNetSpeedInMenuBar() }

                tuningToggleRow(
                    title: "启动与唤醒自动恢复上次策略",
                    isOn: store.autoRestoreOnLaunch
                ) { store.actionDelegate?.handleToggleAutoRestore() }

                tuningToggleRow(
                    title: "登录时自动启动",
                    isOn: store.launchAtLoginEnabled
                ) { store.actionDelegate?.handleToggleLaunchAtLogin() }
            }
            .padding(.top, 4)
        } label: {
            Label("高级内核调校与偏好设置", systemImage: "slider.horizontal.3")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func tuningToggleRow(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: Binding(get: { isOn }, set: { _ in action() }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }

    // MARK: - 错误横幅与底栏

    private func errorBanner(message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                store.actionDelegate?.handleClearError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private var footerBar: some View {
        HStack {
            Button {
                store.actionDelegate?.handleCopyDiagnosticSnapshot()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: store.copiedToastVisible ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                    Text(store.copiedToastVisible ? "已复制诊断快照" : "复制诊断快照")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(store.copiedToastVisible ? Color.green : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill((store.copiedToastVisible ? Color.green : Color.primary).opacity(0.08))
                )
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                store.actionDelegate?.handleQuitApp()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "power")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("退出")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 视觉与格式辅助

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(0.045))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    }

    private func ecModeColor(_ mode: EcFanMode) -> Color {
        switch mode {
        case .quiet: return .green
        case .balanced: return .blue
        case .performance: return .orange
        }
    }

    private func currentCpuModeTag() -> Int {
        let t = store.thermal
        if t.cpufreqGov != 0 {
            return -t.cpufreqGov
        }
        for opt in Self.cpuModeOptions where opt.tag > 0 {
            if abs(t.cpufreqKhz - opt.tag) < 25000 {
                return opt.tag
            }
        }
        return 1670400
    }

    private func formatSignedMa(_ ma: Int) -> String {
        if ma > 0 { return "+\(ma) mA" }
        if ma < 0 { return "\(ma) mA" }
        return "0 mA"
    }

    private func formatSignedWatts(_ w: Double) -> String {
        if w > 0.05 { return String(format: "+%.1fW", w) }
        if w < -0.05 { return String(format: "%.1fW", w) }
        return "0.0W"
    }
}
