import SwiftUI

/// 内联「自定义控制台」设置页（灵感致谢 ErhaiStatus：点击顶栏滑块按钮原位切入，所见即所得）
struct CustomizeView: View {
    @ObservedObject var store: TelemetryStore

    private let cardFill = Color.white.opacity(0.048)
    private let cardStroke = Color.white.opacity(0.085)

    var body: some View {
        VStack(spacing: 10) {
            menuBarSection
            quickControlPlacementSection
            panelModulesSection
            refreshAndLifecycleSection
            generalSection
            bottomActionStrip
        }
    }

    // MARK: - 1. 菜单栏显示项自由组合

    private var menuBarSection: some View {
        let mb = store.preferences.menuBar
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("菜单栏显示项", systemImage: "menubar.rectangle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("实时生效 · 固定宽防抖")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.85))
            }

            toggleRow("电量、限充与快充实心闪电", isOn: mb.showBattery) { val in
                updatePrefs { $0.menuBar.showBattery = val }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("功耗指示格式")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    ForEach(MenuBarPowerMode.allCases) { mode in
                        let selected = (mb.powerMode == mode)
                        Button {
                            updatePrefs { $0.menuBar.powerMode = mode }
                        } label: {
                            Text(mode.shortTitle)
                                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            toggleRow("CPU 占用百分比", isOn: mb.showCpuPercent) { val in
                updatePrefs { $0.menuBar.showCpuPercent = val }
            }
            toggleRow("内存占用百分比", isOn: mb.showMemoryPercent) { val in
                updatePrefs { $0.menuBar.showMemoryPercent = val }
            }
            toggleRow("SoC 最高温度", isOn: mb.showTemp) { val in
                updatePrefs { $0.menuBar.showTemp = val }
            }
            toggleRow("EC 风扇转速", isOn: mb.showFan) { val in
                updatePrefs { $0.menuBar.showFan = val }
            }
            toggleRow("实时网速", isOn: mb.showNetwork) { val in
                updatePrefs { $0.menuBar.showNetwork = val }
            }
            if mb.showNetwork {
                toggleRow("样式 A 粉紫/蔚蓝双行堆叠网速", isOn: mb.networkDualStacked) { val in
                    updatePrefs { $0.menuBar.networkDualStacked = val }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 2. 快捷开关落位矩阵（每项独立支持面板与菜单栏钉选）

    private var quickControlPlacementSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("快捷开关落位", systemImage: "bolt.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("每项可单独钉在顶栏")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.85))
            }

            HStack {
                Text("控制开关")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("面板")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .center)
                Text("菜单栏")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .center)
            }
            .padding(.bottom, 2)

            ForEach(store.allQuickControls) { item in
                let placement = store.preferences.placement(for: item.id)
                HStack(spacing: 8) {
                    Image(systemName: item.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(item.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    checkboxButton(checked: placement.showInPanel) {
                        var next = placement
                        next.showInPanel.toggle()
                        updatePrefs { $0.setPlacement(next, for: item.id) }
                    }
                    .frame(width: 38)
                    checkboxButton(checked: placement.pinToMenuBar) {
                        var next = placement
                        next.pinToMenuBar.toggle()
                        updatePrefs { $0.setPlacement(next, for: item.id) }
                    }
                    .frame(width: 44)
                }
                .padding(.vertical, 1.5)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 3. 系统概览面板模块显隐

    private var panelModulesSection: some View {
        let pm = store.preferences.panelModules
        return VStack(alignment: .leading, spacing: 7) {
            Label("概览面板模块", systemImage: "square.grid.2x2")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            toggleRow("顶部四扬声器与 AI 降噪麦快捷条", isOn: pm.showAudioQuickBar) { val in
                updatePrefs { $0.panelModules.showAudioQuickBar = val }
            }
            toggleRow("处理器与内存双列卡片", isOn: pm.showCpuAndMemory) { val in
                updatePrefs { $0.panelModules.showCpuAndMemory = val }
            }
            toggleRow("实时网络双线折线图卡片", isOn: pm.showNetwork) { val in
                updatePrefs { $0.panelModules.showNetwork = val }
            }
            toggleRow("硬件与系统总览卡片（Wave 1）", isOn: pm.showHardwareOverview) { val in
                updatePrefs { $0.panelModules.showHardwareOverview = val }
            }
            toggleRow("快捷控制中心网格", isOn: pm.showQuickControls) { val in
                updatePrefs { $0.panelModules.showQuickControls = val }
            }
            toggleRow("显示「重启到其他系统」卡片", isOn: pm.showBootSwitch) { val in
                updatePrefs { $0.panelModules.showBootSwitch = val }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 4. 后台刷新节拍与零唤醒节能策略

    private var refreshAndLifecycleSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("后台刷新与零唤醒节能", systemImage: "leaf.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("息屏停采")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.14)))
            }

            HStack(spacing: 5) {
                ForEach(RefreshIntervalOption.allCases) { opt in
                    let selected = (store.preferences.refreshInterval == opt)
                    Button {
                        updatePrefs { $0.refreshInterval = opt }
                    } label: {
                        Text(opt.shortTitle)
                            .font(.system(size: 10, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(selected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("面板关闭时按此间隔低频采样；打开悬浮窗、开启静音自适应、一键速冷或 CSV 录制时自动切回 1s；息屏、休眠与切换用户自动停采。")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 5. 常规与更新偏好

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            toggleRow("默认展开概览详细参数", isOn: store.preferences.defaultExpandOverviewDetails) { val in
                updatePrefs { $0.defaultExpandOverviewDetails = val }
                store.isOverviewDetailsExpanded = val
            }
            toggleRow("登录时自动打开", isOn: store.launchAtLoginEnabled) { _ in
                store.actionDelegate?.handleToggleLaunchAtLogin()
            }
            toggleRow("开机 / 唤醒自动恢复限充与 EC", isOn: store.autoRestoreOnLaunch) { _ in
                store.actionDelegate?.handleToggleAutoRestore()
            }
            toggleRow("每日无痕检查 GitHub 新版本", isOn: store.preferences.checkUpdatesDaily) { val in
                updatePrefs { $0.checkUpdatesDaily = val }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 6. 底部恢复默认与开源致谢入口

    private var bottomActionStrip: some View {
        HStack {
            Button {
                store.actionDelegate?.handleResetPreferencesToDefault()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .semibold))
                    Text("恢复默认设置")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                store.actionDelegate?.handleOpenAboutAndUpdates(triggerCheck: false)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10, weight: .semibold))
                    Text("致谢 ErhaiStatus (BSD)")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.045)))
            }
            .buttonStyle(.plain)
            .help("查看引入代码、灵感来源、更新日志与 BSD-2-Clause-Patent 完整许可")
        }
    }

    // MARK: - 内部控件辅助

    private func toggleRow(_ title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: Binding(get: { isOn }, set: { onChange($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Color(red: 0.20, green: 0.78, blue: 0.45))
                .controlSize(.mini)
        }
    }

    private func checkboxButton(checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(checked ? Color.accentColor : Color.secondary.opacity(0.6))
        }
        .buttonStyle(.plain)
    }

    private func updatePrefs(_ mutate: (inout ControlBarPreferences) -> Void) {
        var next = store.preferences
        mutate(&next)
        store.actionDelegate?.handleUpdatePreferences(next)
    }
}
