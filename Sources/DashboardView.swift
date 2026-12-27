import SwiftUI

/// X1EControlBar v2.0.0 控制面板主视图
/// 采用顶部三栏导航（系统概览 | 功耗与散热 | 音效工坊）+ 原位内联「自定义」页
/// 防 Adreno 闪烁铁律：全程使用非透明深空暗黑线性渐变底板，绝不叠加 CABackdropLayer / NSVisualEffectView
struct DashboardView: View {
    @ObservedObject var store: TelemetryStore
    var useScrollView: Bool = true
    var defaultExpandDiagnostics: Bool = false
    var useDarkCardStyle: Bool = true
    var maxScrollHeight: CGFloat = 700

    @State private var showDiagnosticsCard: Bool = false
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
        defaultExpandDiagnostics: Bool = false,
        useDarkCardStyle: Bool = true,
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

            if !store.isCustomizeMode {
                // 顶部三栏分段导航：系统概览 | 功耗与散热 | 音效工坊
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
            }

            Divider().opacity(0.45)

            if useScrollView {
                ScrollView(.vertical, showsIndicators: false) {
                    cardsStack
                }
                .frame(maxHeight: maxScrollHeight)
            } else {
                cardsStack
            }

            if !store.isCustomizeMode {
                Divider().opacity(0.45)

                footerBar
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .frame(width: 410)
        .background(
            // 强制非透明深空暗黑实色线性渐变，彻底杜绝 Adreno GPU 毛玻璃闪烁与合成开销
            LinearGradient(
                colors: [Color(red: 0.105, green: 0.118, blue: 0.149), Color(red: 0.075, green: 0.086, blue: 0.114)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .environment(\.colorScheme, .dark)

        if useDarkCardStyle {
            content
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

            if store.isCustomizeMode {
                CustomizeView(store: store)
            } else {
                switch store.selectedTab {
                case .overview:
                    if store.preferences.panelModules.showAudioQuickBar {
                        audioQuickBar
                    }
                    BentoOverviewSection(store: store)

                case .powerThermal:
                    strategyControlStrip
                    PowerCurveView(store: store)
                    thermalControlCard
                    batteryControlCard
                    diagnosticsAndCaptureCard
                    advancedDrawerCard

                case .audio:
                    AudioStudioView(store: store)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - 顶栏（正常态与内联自定义态共用位置，零视觉跳变）

    private var headerBar: some View {
        HStack(spacing: 8) {
            if store.isCustomizeMode {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.24, green: 0.56, blue: 0.98), Color(red: 0.42, green: 0.36, blue: 0.96)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("自定义控制台")
                        .font(.system(size: 13.5, weight: .bold))
                    Text("菜单栏自由组合 · 快捷开关落位 · 节能频率")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        store.actionDelegate?.handleToggleCustomizeMode()
                    }
                } label: {
                    Text("完成")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor))
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: "command")
                    .font(.system(size: 13.5, weight: .bold))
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
                        Text("Yoga Slim 7x")
                            .font(.system(size: 13.5, weight: .bold))

                        Button {
                            store.actionDelegate?.handleOpenAboutAndUpdates(triggerCheck: false)
                        } label: {
                            HStack(spacing: 3) {
                                if case .updateAvailable = store.updateStatus {
                                    Circle().fill(Color.blue).frame(width: 5, height: 5)
                                }
                                Text("v2.0.0")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color(red: 0.35, green: 0.88, blue: 0.62))
                            }
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.green.opacity(0.16)))
                        }
                        .buttonStyle(.plain)
                        .help("打开关于、检查更新与开源致谢")

                        if store.isDemoMode {
                            Text("DEMO")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange.opacity(0.16)))
                        }
                    }
                    Text(headerSubtitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                // 置顶 / 弹出悬浮窗
                headerIconButton(
                    symbol: useDarkCardStyle
                        ? (store.isAlwaysOnTop ? "pin.fill" : "pin.slash")
                        : (store.isDetachedWindowOpen ? "pin.fill" : "macwindow.on.rectangle"),
                    active: useDarkCardStyle ? store.isAlwaysOnTop : store.isDetachedWindowOpen,
                    help: useDarkCardStyle ? (store.isAlwaysOnTop ? "取消窗口置顶" : "置顶显示悬浮窗") : "打开独立悬浮窗"
                ) {
                    if useDarkCardStyle {
                        store.actionDelegate?.handleToggleAlwaysOnTop()
                    } else {
                        store.actionDelegate?.handleToggleDetachedWindow()
                    }
                }

                // 原位切入内联「自定义」页
                headerIconButton(
                    symbol: "slider.horizontal.3",
                    active: store.isCustomizeMode,
                    help: "自定义菜单栏显示项、快捷开关落位与低频刷新间隔"
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        store.actionDelegate?.handleToggleCustomizeMode()
                    }
                }

                // 立即刷新
                headerIconButton(
                    symbol: "arrow.clockwise",
                    active: false,
                    help: "立即刷新全部遥测数据"
                ) {
                    store.actionDelegate?.handleManualRefresh()
                }

                // 收起独立悬浮窗
                if useDarkCardStyle {
                    headerIconButton(
                        symbol: "xmark",
                        active: false,
                        help: "收起悬浮窗（点击菜单栏图标可随时再打开）"
                    ) {
                        store.actionDelegate?.handleToggleDetachedWindow()
                    }
                }
            }
        }
    }

    private func headerIconButton(symbol: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 25, height: 25)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var headerSubtitle: String {
        switch store.selectedTab {
        case .overview:
            let bgRate = "\(store.preferences.refreshInterval.rawValue)s 节能采样"
            let osShort = store.systemOverview.osVersionSummary.isEmpty ? "macOS" : store.systemOverview.osVersionSummary.components(separatedBy: " (").first ?? "macOS"
            return "\(osShort) · \(store.strategy.shortTitle) · \(bgRate)"
        case .powerThermal:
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
        case .audio:
            return "X1EAudio 四扬声器 DSP & RNNoise AI 降噪麦 · 0.15s 免密热切"
        }
    }

    // MARK: - 概览页顶部音麦双态极简快捷条

    private var audioQuickBar: some View {
        let cfg = store.audio.config
        let micDev = store.audio.micDevice
        let micBadgeText: String = {
            if cfg.micMute { return "已闭麦" }
            if micDev.isNoiseReducedSelected { return cfg.micNsEnable ? "AI 降噪 · 开启" : "降噪麦(直通)" }
            if micDev.isRawSelected { return "原始双麦" }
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
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.048)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.085), lineWidth: 1))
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
                        .foregroundStyle(cfg.micMute ? .red : (micDev.isNoiseReducedSelected ? .green : .primary))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7.5)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(cfg.micMute ? Color.red.opacity(0.14) : Color.white.opacity(0.048)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(cfg.micMute ? Color.red.opacity(0.35) : Color.white.opacity(0.085), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 功耗与散热 Tab：统一调控策略条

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
                                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.035))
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

    // MARK: - 散热与 EC63-quiet55 协同控制卡片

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

            HStack(spacing: 8) {
                fanStatusBox(t: t, mode: currentEcMode)
                tempStatusBox(t: t)
            }

            quickCoolButton(hasEcSysctl: hasEcSysctl, t: t)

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
                                    .fill(isActive ? Color.accentColor.opacity(0.16) : Color.white.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isActive ? Color.accentColor.opacity(0.65) : Color.white.opacity(0.06), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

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
                                        .fill(isSelected ? ecModeColor(mode).opacity(0.16) : Color.white.opacity(0.04))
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
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.04)))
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
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.04)))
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

    // MARK: - 升级版电池与 PMIC 硬件限充卡片（含 PD 快充胶囊、预计时长与实测输入遥测）

    private var batteryControlCard: some View {
        let b = store.battery
        let battColor: Color = {
            if b.isLimited && b.shipLimitHeld { return .blue }
            if b.isCharging { return .green }
            if b.percent <= 20 { return .red }
            return .green
        }()

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                Label("电池与 PMIC 硬件限充", systemImage: b.isCharging ? "battery.100percent.bolt" : "battery.75percent")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if let badge = b.fastChargeBadge {
                    HStack(spacing: 3) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text(badge)
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(b.isFastCharging ? Color.green : Color.secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill((b.isFastCharging ? Color.green : Color.white).opacity(0.15)))
                } else {
                    Text(b.limitSyncLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(b.isLimited ? .blue : .secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(b.percent)%")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)

                    Text(b.stateLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(battColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(battColor.opacity(0.15)))

                    Spacer()

                    if b.externalConnected && b.inputVoltageMv > 0 {
                        Text(String(format: "输入 %.1fV · %.2fA", Double(b.inputVoltageMv) / 1000.0, Double(b.inputCurrentMa) / 1000.0))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        let powerText = formatSignedWatts(b.powerWatts)
                        let curText = formatSignedMa(b.instantAmperageMa)
                        Text("\(curText) · \(powerText)")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                GeometryReader { geo in
                    let pctRatio = CGFloat(min(100, max(0, b.percent))) / 100.0
                    let limitRatio = CGFloat(min(100, max(50, b.limitStopSoc))) / 100.0
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.09))
                        Capsule().fill(battColor.gradient).frame(width: max(4, geo.size.width * pctRatio))
                        if b.isLimited {
                            Rectangle()
                                .fill(Color.white.opacity(0.8))
                                .frame(width: 2, height: 10)
                                .offset(x: max(0, min(geo.size.width - 2, geo.size.width * limitRatio - 1)))
                        }
                    }
                }
                .frame(height: 7)

                HStack {
                    let voltDesc = String(format: "%.2fV", Double(b.voltageMv) / 1000.0)
                    let tempDesc = String(format: "%.1f°C", b.batteryTempC)
                    let etaPart = b.etaSummary.map { " · \($0)" } ?? ""
                    Text("健康 \(b.healthPercent)% · 循环 \(b.cycleCount)次 · \(voltDesc) · \(tempDesc)\(etaPart)")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if b.isLimited && b.fastChargeBadge != nil {
                        Text(b.shipLimitHeld ? "PMIC 握手生效" : b.limitSyncLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.blue)
                    }
                }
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
                                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.white.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.65) : Color.white.opacity(0.06), lineWidth: 1)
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

    // MARK: - 折叠抽屉 1：PSCI / DDR / USB 诊断与 30 列 CSV 功耗录制

    private var diagnosticsAndCaptureCard: some View {
        let t = store.thermal
        return DisclosureGroup(isExpanded: $showDiagnosticsCard) {
            VStack(alignment: .leading, spacing: 9) {
                Divider().opacity(0.35).padding(.top, 4)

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
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.035)))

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
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.035)))
                }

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
                                                .fill(selected ? Color.accentColor.opacity(0.16) : Color.white.opacity(0.04))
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
                                Text(store.isRecordingCapture ? "结束并保存" : "采集 \(captureMinutes) 分钟 CSV")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(store.isRecordingCapture ? Color.white : Color.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(store.isRecordingCapture ? Color.red : Color.accentColor.opacity(0.16))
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
                Label("PSCI / DDR / USB 诊断与 CSV 录制", systemImage: "waveform.path.ecg")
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
                    let idleOk = (t.idle.errors == "0" || t.idle.errors.isEmpty)
                    Text("err=\(t.idle.errors)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(idleOk ? Color.green : Color.orange)
                }
            }
        }
        .padding(12)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    // MARK: - 折叠抽屉 2：高级内核参数微调

    private var advancedDrawerCard: some View {
        DisclosureGroup(isExpanded: $showAdvancedTuning) {
            VStack(alignment: .leading, spacing: 9) {
                Divider().opacity(0.35).padding(.top, 4)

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
                                            .fill(selected ? Color.accentColor.opacity(0.16) : Color.white.opacity(0.05))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.top, 4)
        } label: {
            Label("高级内核参数调校", systemImage: "cpu.fill")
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
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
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
                        .fill((store.copiedToastVisible ? Color.green : Color.white).opacity(0.07))
                )
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                store.actionDelegate?.handleOpenAboutAndUpdates(triggerCheck: false)
            } label: {
                Text("已适配 ErhaiStatus 架构")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.78))
            }
            .buttonStyle(.plain)
            .help("查看引入代码、灵感来源与开源许可证")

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
                        .fill(Color.white.opacity(0.06))
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 视觉与格式辅助

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(0.048))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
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
