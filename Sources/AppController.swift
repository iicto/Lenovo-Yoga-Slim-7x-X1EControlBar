import AppKit
import Foundation
import IOKit.ps
import ServiceManagement
import SwiftUI

/// 支持成为键窗口的无边框深空暗黑圆角悬浮窗（无灰色标题栏遮挡，支持全背景拖拽）
/// 防 Adreno 闪烁红线：禁止挂载 CABackdropLayer / NSVisualEffectView 透明毛玻璃底板
private final class FloatingDashboardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 菜单栏应用核心控制器（v2.0.0）：
/// 统一调度零唤醒双速定时器、模块化菜单栏、独立快捷开关池、纯应用层多系统 Mailbox、无痕更新与 Yoga 硬件调校引擎
final class AppController: NSObject, NSPopoverDelegate, NSWindowDelegate, NSMenuDelegate, DashboardActionDelegate {
    private enum PrefKeys {
        static let strategy = "controlStrategy"
        static let legacyYogaMode = "yogaMode"
        static let displayStyle = "displayStyle"
        static let showNetSpeedInMenuBar = "showNetSpeedInMenuBar"
        static let autoRestoreOnLaunch = "autoRestoreOnLaunch"
        static let savedBatteryLimit = "savedBatteryLimit"
        static let savedThermalProfile = "savedThermalProfile"
        static let savedEcFanMode = "savedEcFanMode"
        static let autoEcThermalAssist = "autoEcThermalAssist"
    }

    private let bridge = SystemBridge.shared
    private let defaults = UserDefaults.standard
    private let cpuSampler = CpuLoadSampler()
    private let systemMetrics = SystemMetricsCollector()
    private let autoGovernor = AutoGovernor()
    private let powerEstimator = CpuPowerEstimator()
    private let menuBarRenderer = MenuBarRenderer()
    private lazy var quickControls = QuickControlsManager(isDemoMode: bridge.isDemoMode)
    private lazy var bootSwitchManager = BootSwitchManager(isDemoMode: bridge.isDemoMode)
    private let updateChecker = UpdateChecker()
    private let store = TelemetryStore()

    private var statusItem: NSStatusItem!
    private var statusAppearanceObservation: NSKeyValueObservation?
    private var lastObservedIsDarkBar: Bool?
    private var isUpdatingStatusBar: Bool = false
    private var popover: NSPopover!
    private var detachedPanel: NSPanel?
    private var isAlwaysOnTop: Bool = true
    private var hasPositionedPanelOnce: Bool = false
    private let contextMenu = NSMenu()

    // 零唤醒双速采样调度状态
    private var tickTimer: Timer?
    private var currentTimerInterval: TimeInterval = 0
    private var isDisplayOrSessionSuspended: Bool = false
    private var powerNotificationSource: CFRunLoopSource?
    private var tickCounter: Int = 0
    private var wakeVerifyWorkItems: [DispatchWorkItem] = []

    // EC 临时增风协同状态（手动一键速冷 / 高温自动借调 0x15，统一收口防冲突）
    private var ecBoostOverlay: EcBoostOverlayKind = .none
    private var ecBoostRestoreMode: EcFanMode = .quiet
    private var ecBoostElapsedSec: Int = 0
    private var ecBoostS0CoolSec: Int = 0
    private var autoEcHotStreak: Int = 0
    private var autoEcCooldownSec: Int = 0
    private let manualQuickCoolMinSec: Int = 6
    private let manualQuickCoolMaxSec: Int = 60
    private let autoEcAssistS0CoolMaxSec: Int = 45

    // 统一策略、偏好与 CSV 录制状态
    private var preferences = ControlBarPreferences()
    private var strategy: ControlStrategy = .nativeSmart
    private var policyStatus: String = ""
    private var lastOnBatteryState: Bool?
    private var capture: PowerCapture?
    private var captureURL: URL?

    // 实时遥测缓存
    private var battery = BatteryTelemetry()
    private var thermal = ThermalTelemetry()
    private var audio = AudioDspTelemetry()
    private var network = NetworkTelemetry()
    private var systemOverview = SystemOverviewSnapshot()
    private var bootSwitchState = BootSwitchState()
    private var audioSaveWorkItem: DispatchWorkItem?
    private var lastAudioWriteAt: Date = .distantPast
    private var cpuSnapshot = CpuLoadSnapshot()
    private var cpuPower = CpuPowerSnapshot()
    private var isAutoQuietActive = false
    private var lastErrorMessage: String?

    private var autoEcThermalAssistEnabled: Bool {
        get {
            if defaults.object(forKey: PrefKeys.autoEcThermalAssist) == nil { return true }
            return defaults.bool(forKey: PrefKeys.autoEcThermalAssist)
        }
        set { defaults.set(newValue, forKey: PrefKeys.autoEcThermalAssist) }
    }

    private var currentDisplayStyle: StatusBarDisplayStyle {
        get {
            let raw = defaults.string(forKey: PrefKeys.displayStyle) ?? ""
            return StatusBarDisplayStyle(rawValue: raw) ?? .withSysPower
        }
        set { defaults.set(newValue.rawValue, forKey: PrefKeys.displayStyle) }
    }

    private var autoRestoreOnLaunch: Bool {
        get {
            if defaults.object(forKey: PrefKeys.autoRestoreOnLaunch) == nil { return true }
            return defaults.bool(forKey: PrefKeys.autoRestoreOnLaunch)
        }
        set { defaults.set(newValue, forKey: PrefKeys.autoRestoreOnLaunch) }
    }

    // MARK: - 生命周期

    func start() {
        preferences = ControlBarPreferences.load(from: defaults)
        store.actionDelegate = self
        store.isDemoMode = bridge.isDemoMode
        store.preferences = preferences
        store.isOverviewDetailsExpanded = preferences.defaultExpandOverviewDetails
        store.historyProvider = { [weak self] window in
            guard let self = self else { return ([], PowerWindowStats()) }
            return (self.powerEstimator.samples(for: window), self.powerEstimator.stats(for: window))
        }

        // 绑定快捷开关外部硬件联动（一键速冷 / 全局闭麦 / 音效直通）
        configureQuickControls()

        // 绑定无痕更新检查回调
        updateChecker.onStatusChanged = { [weak self] st in
            guard let self else { return }
            self.store.updateStatus = st
        }

        let snapshotPath = parseSnapshotOutputPath()
        if snapshotPath == nil {
            setupStatusItem()
            setupPopover()
            quickControls.syncPinnedMenuBarItems(placements: preferences.quickControlPlacements)
        }

        cpuSnapshot = bridge.isDemoMode ? bridge.makeDemoCpuLoadSnapshot() : cpuSampler.sample()
        systemOverview = bridge.isDemoMode
            ? systemMetrics.sampleDemo(tick: 1, avgBusyPct: cpuSnapshot.avgBusyPct)
            : systemMetrics.sample(mask: .all)
        bootSwitchState = bootSwitchManager.probeState()

        // 迁移并确定初始策略（优先新键 -> 兼容旧键 -> 兼容 v1.4.0 savedThermalProfile -> 默认原生节能）
        if let saved = ControlStrategy.fromStored(defaults.string(forKey: PrefKeys.strategy)) {
            strategy = saved
        } else if let legacy = ControlStrategy.fromStored(defaults.string(forKey: PrefKeys.legacyYogaMode)) {
            strategy = legacy
        } else if defaults.string(forKey: PrefKeys.savedThermalProfile) == ThermalProfilePreset.autoQuiet.rawValue {
            strategy = .autoQuiet
        } else {
            strategy = .nativeSmart
        }

        applySavedConfigIfNeededOnLaunch()

        // 演示模式下预填充 28 秒历史点，打开界面立即可见流畅实时曲线
        if bridge.isDemoMode {
            seedDemoPowerHistory()
        }

        if let outPath = snapshotPath {
            renderOfflineSnapshotAndExit(to: outPath)
            return
        }

        registerLifecycleObservers()
        registerPowerSourceNotification()
        reconcileSamplingTimer()

        if preferences.checkUpdatesDaily {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
                guard let self, self.preferences.checkUpdatesDaily else { return }
                self.updateChecker.checkIfDue(isDemoMode: self.bridge.isDemoMode)
            }
        }

        if ProcessInfo.processInfo.arguments.contains("--open-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.openDetachedWindow()
            }
        }
    }

    /// 应用退出前清理临时 GPU 策略、保存进行中的 CSV 录制、释放快捷开关断言与 CGEventTap
    func prepareForTermination() {
        cancelPendingWakeVerify()
        stopSamplingTimer()
        unregisterPowerSourceNotification()
        quickControls.cleanupOnTermination()
        _ = bridge.applyBatteryGPU(false)
        lastOnBatteryState = nil
        finishCapture()
        cancelEcBoostOverlay(restoreHardware: true)
    }

    private func configureQuickControls() {
        quickControls.externalStateProvider = { [weak self] id in
            guard let self else { return .off }
            switch id {
            case "quick-cool":
                return self.ecBoostOverlay == .manualQuickCool ? .on : .off
            case "mic-mute":
                return self.audio.config.micMute ? .on : .off
            case "audio-bypass":
                return self.audio.config.bypass ? .on : .off
            default:
                return .off
            }
        }
        quickControls.externalSubtitleProvider = { [weak self] id in
            guard let self else { return "" }
            switch id {
            case "quick-cool":
                if self.ecBoostOverlay == .manualQuickCool {
                    let remain = max(0, self.manualQuickCoolMaxSec - self.ecBoostElapsedSec)
                    return "速冷 \(remain)s"
                }
                if let mode = EcFanMode(rawValue: Int32(self.thermal.ecModeRaw)) {
                    return "EC \(mode.hexLabel)"
                }
                return "EC 静音"
            case "mic-mute":
                return self.audio.config.micMute ? "已闭麦" : "拾音正常"
            case "audio-bypass":
                return self.audio.config.bypass ? "硬件直通" : "DSP 生效"
            default:
                return ""
            }
        }
        quickControls.externalToggleHandler = { [weak self] id in
            guard let self else { return }
            switch id {
            case "quick-cool":
                self.handleToggleQuickCool()
            case "mic-mute":
                self.handleToggleMicMute()
            case "audio-bypass":
                self.handleToggleAudioBypass(enabled: self.audio.config.bypass)
            default:
                break
            }
        }
        quickControls.onStateChanged = { [weak self] in
            guard let self else { return }
            if self.store.isUIVisible {
                self.pushStateToStore()
            }
        }
    }

    private static func isDarkAppearance(_ appearance: NSAppearance) -> Bool {
        let best = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        return best == .darkAqua || best == .vibrantDark
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            lastObservedIsDarkBar = Self.isDarkAppearance(button.effectiveAppearance)
            // 防 KVO 死循环红线：严格保留去重 + isUpdatingStatusBar 防重入
            statusAppearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] observedButton, _ in
                guard let self, !self.isUpdatingStatusBar else { return }
                let newIsDark = Self.isDarkAppearance(observedButton.effectiveAppearance)
                guard newIsDark != self.lastObservedIsDarkBar else { return }
                self.lastObservedIsDarkBar = newIsDark
                self.menuBarRenderer.invalidate()
                DispatchQueue.main.async { [weak self] in
                    self?.updateStatusBarAppearance()
                }
            }
        }
        contextMenu.autoenablesItems = false
        contextMenu.delegate = self
    }

    private func setupPopover() {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        let hosting = NSHostingController(rootView: DashboardView(store: store, useDarkCardStyle: true))
        pop.contentViewController = hosting
        popover = pop
    }

    // MARK: - 零唤醒双速定时器与息屏/休眠/电源事件监听

    private func desiredSamplingInterval() -> TimeInterval? {
        if isDisplayOrSessionSuspended {
            return nil
        }
        let needsHighFreq = store.isUIVisible
            || (strategy == .autoQuiet && isAutoQuietActive)
            || ecBoostOverlay != .none
            || capture != nil
        return needsHighFreq ? 1.0 : preferences.refreshInterval.seconds
    }

    private func reconcileSamplingTimer() {
        guard let target = desiredSamplingInterval() else {
            stopSamplingTimer()
            store.effectiveSamplingIntervalSec = 0
            return
        }
        store.effectiveSamplingIntervalSec = target
        if tickTimer != nil, abs(currentTimerInterval - target) < 0.01 {
            return
        }
        stopSamplingTimer()
        let timer = Timer(timeInterval: target, repeats: true) { [weak self] _ in
            self?.handleSamplingTick()
        }
        // 允许系统对齐合并唤醒，低频后台态省电收益更显著
        timer.tolerance = target <= 1.0 ? 0.10 : min(1.5, target * 0.25)
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
        currentTimerInterval = target
    }

    private func stopSamplingTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
        currentTimerInterval = 0
    }

    private func registerLifecycleObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(handleSystemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleSystemWake), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleScreenOrSessionSuspended), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleScreenOrSessionResumed), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleScreenOrSessionSuspended), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleScreenOrSessionResumed), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    private func registerPowerSourceNotification() {
        guard !bridge.isDemoMode else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { ctx in
            guard let ctx else { return }
            let controller = Unmanaged<AppController>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async {
                controller.handlePowerSourceChanged()
            }
        }
        if let unmanaged = IOPSNotificationCreateRunLoopSource(callback, context) {
            let source = unmanaged.takeRetainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerNotificationSource = source
        }
    }

    private func unregisterPowerSourceNotification() {
        if let src = powerNotificationSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            powerNotificationSource = nil
        }
    }

    private func handlePowerSourceChanged() {
        guard !isDisplayOrSessionSuspended else { return }
        battery = bridge.readBatteryTelemetry()
        updateNativeBatteryGpuPolicy()
        updateStatusBarAppearance()
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    @objc private func handleScreenParametersChanged() {
        systemMetrics.invalidateDisplayCache()
        if store.isUIVisible {
            systemOverview = bridge.isDemoMode
                ? systemMetrics.sampleDemo(tick: tickCounter, avgBusyPct: cpuSnapshot.avgBusyPct)
                : systemMetrics.sample(mask: .all)
            pushStateToStore()
        }
    }

    /// 息屏或切换用户：彻底停采（0 定时器唤醒），清空差分基线防醒来尖峰
    @objc private func handleScreenOrSessionSuspended() {
        isDisplayOrSessionSuspended = true
        stopSamplingTimer()
        cpuSampler.reset()
        systemMetrics.reset()
        bridge.resetNetworkMonitor()
        network.rxBytesPerSec = 0
        network.txBytesPerSec = 0
        store.effectiveSamplingIntervalSec = 0
    }

    /// 亮屏或切回用户：恢复双速调度并无尖峰刷新
    @objc private func handleScreenOrSessionResumed() {
        isDisplayOrSessionSuspended = false
        cpuSampler.reset()
        systemMetrics.reset()
        bridge.resetNetworkMonitor()
        reconcileSamplingTimer()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    @objc private func handleSystemWillSleep() {
        isDisplayOrSessionSuspended = true
        stopSamplingTimer()
        cancelPendingWakeVerify()
        _ = bridge.applyBatteryGPU(false)
        lastOnBatteryState = nil
        finishCapture()
        cancelEcBoostOverlay(restoreHardware: true)
        cpuSampler.reset()
        systemMetrics.reset()
        autoGovernor.resetToQuiet()
        powerEstimator.resetSmoothing()
        bridge.resetNetworkMonitor()
        network.rxBytesPerSec = 0
        network.txBytesPerSec = 0
    }

    @objc private func handleSystemWake() {
        isDisplayOrSessionSuspended = false
        cancelPendingWakeVerify()
        cpuSampler.reset()
        systemMetrics.reset()
        autoGovernor.resetToQuiet()
        powerEstimator.resetSmoothing()
        bridge.resetPLD()
        bridge.resetNetworkMonitor()
        network.rxBytesPerSec = 0
        network.txBytesPerSec = 0
        lastOnBatteryState = nil

        if autoRestoreOnLaunch && strategy != .monitorOnly {
            if strategy == .autoQuiet || strategy == .manual {
                restoreSavedThermalAndEc(verifyBatteryLimit: false)
            }
            for (idx, delay) in [1.5, 4.0].enumerated() {
                let verifyBattery = (idx == 0)
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.autoRestoreOnLaunch, self.strategy != .monitorOnly else { return }
                    self.verifyAndHealAfterWake(verifyBatteryLimit: verifyBattery)
                }
                wakeVerifyWorkItems.append(work)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
        reconcileSamplingTimer()
        refreshAllTelemetry(recordPowerPoint: true)
    }

    private func cancelPendingWakeVerify() {
        wakeVerifyWorkItems.forEach { $0.cancel() }
        wakeVerifyWorkItems.removeAll()
    }

    private func applySavedConfigIfNeededOnLaunch() {
        battery = bridge.readBatteryTelemetry()
        isAutoQuietActive = (strategy == .autoQuiet)

        if autoRestoreOnLaunch && strategy != .monitorOnly {
            if strategy == .autoQuiet || strategy == .manual {
                restoreSavedThermalAndEc(verifyBatteryLimit: true)
            } else {
                // 原生节能策略：保留内核 gov=3，仅护航电池限充与用户保存的 EC 静音档
                restoreSavedEcAndBatteryLimitOnly()
            }
        }
        refreshAllTelemetry(recordPowerPoint: true)
    }

    private func seedDemoPowerHistory() {
        let now = Date()
        for offset in stride(from: 27, through: 1, by: -1) {
            var t = bridge.readThermalTelemetry(includeDiagnostics: true)
            let b = bridge.readBatteryTelemetry()
            let c = bridge.makeDemoCpuLoadSnapshot()
            t.pld = bridge.nextPLD()
            _ = powerEstimator.recordSample(
                thermal: t,
                battery: b,
                cpuSnapshot: c,
                isDemoMode: true,
                timestamp: now.addingTimeInterval(Double(-offset))
            )
            _ = systemMetrics.sampleDemo(tick: 28 - offset, avgBusyPct: c.avgBusyPct)
        }
        refreshAllTelemetry(recordPowerPoint: true)
    }

    private func restoreSavedEcAndBatteryLimitOnly() {
        let savedEcRaw = Int32(defaults.integer(forKey: PrefKeys.savedEcFanMode))
        if let ecMode = EcFanMode(rawValue: savedEcRaw) {
            _ = bridge.setEcFanMode(ecMode)
        }
        scheduleSilentBatteryLimitRestoreIfNeeded()
    }

    private func restoreSavedThermalAndEc(verifyBatteryLimit: Bool) {
        if strategy == .autoQuiet {
            isAutoQuietActive = true
            autoGovernor.resetToQuiet()
            _ = bridge.applyThermalProfile(.autoQuiet)
        } else {
            isAutoQuietActive = false
            let savedRaw = defaults.string(forKey: PrefKeys.savedThermalProfile)
            if let savedRaw = savedRaw, let profile = ThermalProfilePreset(rawValue: savedRaw), profile != .autoQuiet {
                _ = bridge.applyThermalProfile(profile)
            }
        }

        let savedEcRaw = Int32(defaults.integer(forKey: PrefKeys.savedEcFanMode))
        if let ecMode = EcFanMode(rawValue: savedEcRaw) {
            _ = bridge.setEcFanMode(ecMode)
        }

        if verifyBatteryLimit {
            scheduleSilentBatteryLimitRestoreIfNeeded()
        }
    }

    private func scheduleSilentBatteryLimitRestoreIfNeeded() {
        let savedLimitRaw = defaults.integer(forKey: PrefKeys.savedBatteryLimit)
        if let preset = BatteryLimitPreset(rawValue: savedLimitRaw),
           preset != .limit100,
           battery.limitStopSoc != preset.rawValue {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self, self.strategy != .monitorOnly else { return }
                self.bridge.applyBatteryLimitSilentlyIfPermitted(preset) {
                    self.refreshAllTelemetry(recordPowerPoint: false)
                }
            }
        }
    }

    /// 唤醒后核查：修复 PreSleep 遗留压频、EC 档位漂移与电池限充状态
    private func verifyAndHealAfterWake(verifyBatteryLimit: Bool) {
        let t = bridge.readThermalTelemetry(includeDiagnostics: false)
        if strategy == .autoQuiet {
            if !autoGovernor.stage.matches(telemetry: t) {
                _ = bridge.applyAutoStage(autoGovernor.stage)
            }
        } else if strategy == .manual {
            let savedRaw = defaults.string(forKey: PrefKeys.savedThermalProfile)
            if let savedRaw = savedRaw, let profile = ThermalProfilePreset(rawValue: savedRaw),
               profile != .autoQuiet,
               ThermalProfilePreset.match(telemetry: t) != profile {
                _ = bridge.applyThermalProfile(profile)
            }
        }
        if ecBoostOverlay == .none {
            let savedEcRaw = Int32(defaults.integer(forKey: PrefKeys.savedEcFanMode))
            if let ecMode = EcFanMode(rawValue: savedEcRaw), t.ecModeRaw >= 0, t.ecModeRaw != Int(ecMode.rawValue) {
                _ = bridge.setEcFanMode(ecMode)
            }
        }
        if verifyBatteryLimit {
            let savedLimitRaw = defaults.integer(forKey: PrefKeys.savedBatteryLimit)
            if let preset = BatteryLimitPreset(rawValue: savedLimitRaw), preset != .limit100 {
                battery = bridge.readBatteryTelemetry()
                if battery.limitStopSoc != preset.rawValue {
                    bridge.applyBatteryLimitSilentlyIfPermitted(preset) { [weak self] in
                        self?.refreshAllTelemetry(recordPowerPoint: false)
                    }
                }
            }
        }
        refreshAllTelemetry(recordPowerPoint: false)
    }

    // MARK: - 菜单栏点击、Popover 与独立悬浮窗管理

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            toggleDetachedWindow(relativeTo: sender)
            return
        }
        let isRightClick = (event.type == .rightMouseUp) || event.modifierFlags.contains(.option)
        if isRightClick {
            if popover.isShown {
                popover.performClose(nil)
            }
            rebuildContextMenu()
            statusItem.menu = contextMenu
            sender.performClick(nil)
        } else {
            // 左键点击菜单栏默认直接打开/收起深空暗黑圆角独立悬浮窗
            toggleDetachedWindow(relativeTo: sender)
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === contextMenu {
            statusItem.menu = nil
        }
    }

    private func togglePopover(relativeTo button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
            updateUIVisibilityFlag()
        } else {
            store.isUIVisible = true
            reconcileSamplingTimer()
            refreshAllTelemetry(recordPowerPoint: false)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        updateUIVisibilityFlag()
    }

    private func toggleDetachedWindow(relativeTo button: NSStatusBarButton?) {
        if let panel = detachedPanel, panel.isVisible {
            closeDetachedWindow()
        } else {
            openDetachedWindow(relativeTo: button)
        }
    }

    private func openDetachedWindow(relativeTo button: NSStatusBarButton? = nil) {
        if popover.isShown {
            popover.performClose(nil)
        }

        let screen = button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // 三栏结构高度天然精简，仍按屏幕可见高度自适应最大高度防止小屏溢出
        let targetPanelHeight = min(840.0, max(580.0, visibleFrame.height - 28.0))
        let maxScrollHeight = max(460.0, targetPanelHeight - 108.0)

        if let panel = detachedPanel {
            panel.level = isAlwaysOnTop ? .floating : .normal
            if !hasPositionedPanelOnce {
                positionPanel(panel, relativeTo: button, in: visibleFrame)
                hasPositionedPanelOnce = true
            }
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            store.isDetachedWindowOpen = true
            store.isAlwaysOnTop = isAlwaysOnTop
            updateUIVisibilityFlag()
            refreshAllTelemetry(recordPowerPoint: false)
            return
        }

        let rootView = DashboardView(
            store: store,
            useScrollView: true,
            defaultExpandDiagnostics: false,
            useDarkCardStyle: true,
            maxScrollHeight: maxScrollHeight
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

        let panel = FloatingDashboardPanel(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: targetPanelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = isAlwaysOnTop ? .floating : .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentViewController = hosting

        let fittedHeight = min(targetPanelHeight, max(580.0, hosting.view.fittingSize.height))
        panel.setContentSize(NSSize(width: 410, height: fittedHeight))
        positionPanel(panel, relativeTo: button, in: visibleFrame)
        hasPositionedPanelOnce = true

        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        detachedPanel = panel
        store.isDetachedWindowOpen = true
        store.isAlwaysOnTop = isAlwaysOnTop
        updateUIVisibilityFlag()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    private func positionPanel(_ panel: NSPanel, relativeTo button: NSStatusBarButton?, in visibleFrame: NSRect) {
        let size = panel.frame.size
        var originX = visibleFrame.maxX - size.width - 12
        var originY = visibleFrame.maxY - size.height - 8

        if let btn = button, let btnWin = btn.window {
            let btnRect = btnWin.convertToScreen(btn.convert(btn.bounds, to: nil))
            let centeredX = btnRect.midX - size.width * 0.5
            originX = min(visibleFrame.maxX - size.width - 12, max(visibleFrame.minX + 12, centeredX))
            originY = max(visibleFrame.minY + 10, min(visibleFrame.maxY - size.height - 8, btnRect.minY - size.height - 8))
        }
        panel.setFrameOrigin(NSPoint(x: originX.rounded(), y: originY.rounded()))
    }

    private func closeDetachedWindow() {
        detachedPanel?.orderOut(nil)
        store.isDetachedWindowOpen = false
        store.isCustomizeMode = false
        updateUIVisibilityFlag()
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSPanel) === detachedPanel {
            store.isDetachedWindowOpen = false
            store.isCustomizeMode = false
            updateUIVisibilityFlag()
        }
    }

    private func updateUIVisibilityFlag() {
        let panelVisible = detachedPanel?.isVisible ?? false
        let visible = popover.isShown || panelVisible
        let changed = (store.isUIVisible != visible)
        store.isUIVisible = visible
        if changed {
            reconcileSamplingTimer()
        }
    }

    // MARK: - 离线 PNG 截图自测模式（--snapshot <output.png>）

    private func parseSnapshotOutputPath() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "--snapshot"), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private func renderOfflineSnapshotAndExit(to outputPath: String) {
        let args = ProcessInfo.processInfo.arguments
        store.isUIVisible = true
        store.isOverviewDetailsExpanded = args.contains("--expanded")
        store.isCustomizeMode = args.contains("--customize")
        if let tabIdx = args.firstIndex(of: "--tab"), tabIdx + 1 < args.count {
            switch args[tabIdx + 1].lowercased() {
            case "power", "thermal": store.selectedTab = .powerThermal
            case "audio": store.selectedTab = .audio
            default: store.selectedTab = .overview
            }
        }
        pushStateToStore()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            let view = DashboardView(
                store: self.store,
                useScrollView: false,
                defaultExpandDiagnostics: false,
                useDarkCardStyle: true,
                maxScrollHeight: 2400
            )
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.frame = NSRect(x: 0, y: 0, width: 410, height: 10)
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            let targetSize = NSSize(width: 410, height: max(420, ceil(fit.height)))
            hosting.frame = NSRect(origin: .zero, size: targetSize)
            hosting.layoutSubtreeIfNeeded()

            // 挂载至离屏窗口保证 SwiftUI 动画/渐变/SF Symbol 完整光栅化
            let win = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: targetSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.isOpaque = false
            win.backgroundColor = .clear
            win.appearance = NSAppearance(named: .darkAqua)
            win.contentView = hosting
            win.orderBack(nil)
            hosting.displayIfNeeded()

            let scale: CGFloat = 2.0
            let pixelW = Int(targetSize.width * scale)
            let pixelH = Int(targetSize.height * scale)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                fputs("❌ 创建位图缓冲失败\n", stderr)
                NSApp.terminate(nil)
                return
            }
            rep.size = targetSize
            hosting.cacheDisplay(in: hosting.bounds, to: rep)

            if let png = rep.representation(using: .png, properties: [:]) {
                do {
                    try png.write(to: URL(fileURLWithPath: outputPath))
                    print("✅ 离线截图已导出: \(outputPath) (\(pixelW)x\(pixelH))")
                } catch {
                    fputs("❌ 写入截图失败: \(error.localizedDescription)\n", stderr)
                }
            }
            win.orderOut(nil)
            NSApp.terminate(nil)
        }
    }

    // MARK: - 右键精简快捷菜单

    private func rebuildContextMenu() {
        contextMenu.removeAllItems()

        let sysPart = cpuPower.displayPld.map { String(format: "SYS %.1fW · ", $0.systemW) } ?? ""
        let netPart = network.isConnected ? " · ↓\(network.compactRxText) ↑\(network.compactTxText)" : ""
        let header = NSMenuItem(
            title: String(
                format: "Yoga Slim 7x v2.0 · %@CPU %.1fW · %d%% · %d RPM%@",
                sysPart, cpuPower.totalWatts, battery.percent, max(0, thermal.ecFanRpm), netPart
            ),
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        contextMenu.addItem(header)
        contextMenu.addItem(.separator())

        let winTitle = store.isDetachedWindowOpen ? "收回控制悬浮窗" : "打开控制悬浮窗"
        contextMenu.addItem(makeContextItem(title: winTitle, action: #selector(ctxToggleDetachedWindow)))
        contextMenu.addItem(makeContextItem(title: "🎛 自定义菜单栏与面板…", action: #selector(ctxOpenCustomize)))

        // 快捷开关子菜单
        let qcSub = NSMenu()
        for item in quickControls.allControlDefinitions() {
            let m = makeContextItem(title: "\(item.label)（\(item.subtitle)）", action: #selector(ctxToggleQuickControlById(_:)))
            m.representedObject = item.id
            m.state = (item.state == .on) ? .on : .off
            qcSub.addItem(m)
        }
        let qcRoot = NSMenuItem(title: "⚡ 快捷控制中心", action: nil, keyEquivalent: "")
        qcRoot.submenu = qcSub
        contextMenu.addItem(qcRoot)

        // 仿 SoundSource 音效预设右键快捷子菜单
        let audioSub = NSMenu()
        let audioToggleTitle = audio.config.bypass ? "🔊 开启音效处理" : "🔇 切换为原始直通 (Bypass)"
        audioSub.addItem(makeContextItem(title: audioToggleTitle, action: #selector(ctxToggleAudioBypass)))
        audioSub.addItem(.separator())
        for (idx, preset) in AudioDspPreset.allCases.enumerated() where preset != .bypass {
            let pItem = makeContextItem(title: "\(preset.title) · \(preset.subtitle)", action: #selector(ctxSelectAudioPreset(_:)), tag: idx)
            pItem.state = (!audio.config.bypass && audio.config.activePreset == preset) ? .on : .off
            audioSub.addItem(pItem)
        }
        let audioMenuTitle = audio.config.bypass ? "🎛 音效：原始直通" : "🎛 音效：\(audio.config.activePreset.title)"
        let audioRoot = NSMenuItem(title: audioMenuTitle, action: nil, keyEquivalent: "")
        audioRoot.submenu = audioSub
        contextMenu.addItem(audioRoot)

        // AI 降噪麦克风右键快捷子菜单
        let micSub = NSMenu()
        let muteTitle = audio.config.micMute ? "🔊 解除全局闭麦" : "🔇 一键全局闭麦 (Mute)"
        micSub.addItem(makeContextItem(title: muteTitle, action: #selector(ctxToggleMicMute)))
        micSub.addItem(.separator())
        let nsDevItem = makeContextItem(title: "AI 降噪麦（RNNoise 推荐）", action: #selector(ctxSelectMicNoiseReduced))
        nsDevItem.state = audio.micDevice.isNoiseReducedSelected ? .on : .off
        nsDevItem.isEnabled = audio.micDevice.hasNoiseReducedDevice
        micSub.addItem(nsDevItem)
        let rawDevItem = makeContextItem(title: "原始双麦（Yoga Slim 7x Audio）", action: #selector(ctxSelectMicRaw))
        rawDevItem.state = audio.micDevice.isRawSelected ? .on : .off
        rawDevItem.isEnabled = audio.micDevice.hasRawDevice
        micSub.addItem(rawDevItem)
        micSub.addItem(.separator())
        for (idx, mp) in MicNoisePreset.allCases.enumerated() {
            let item = makeContextItem(title: "强度：\(mp.title) (\(mp.subtitle))", action: #selector(ctxSelectMicPreset(_:)), tag: idx)
            item.state = (audio.config.micNsEnable && abs(audio.config.micNsStrength - mp.strength) < 0.03) ? .on : .off
            micSub.addItem(item)
        }
        let micStateText: String
        if audio.config.micMute {
            micStateText = "已闭麦"
        } else if audio.micDevice.isNoiseReducedSelected {
            micStateText = audio.config.micNsEnable ? "AI 降噪 \(Int((audio.config.micNsStrength * 100).rounded()))%" : "降噪麦(直通)"
        } else if audio.micDevice.isRawSelected {
            micStateText = "原始双麦"
        } else {
            micStateText = audio.micDevice.defaultDeviceName
        }
        let micRoot = NSMenuItem(title: "🎙 麦克风：\(micStateText)", action: nil, keyEquivalent: "")
        micRoot.submenu = micSub
        contextMenu.addItem(micRoot)

        let coolTitle = ecBoostOverlay == .manualQuickCool ? "⏹ 停止一键速冷" : "❄️ 一键速冷至静音停转"
        let coolItem = makeContextItem(title: coolTitle, action: #selector(ctxToggleQuickCool))
        coolItem.isEnabled = (thermal.ecModeRaw >= 0)
        contextMenu.addItem(coolItem)

        contextMenu.addItem(.separator())

        for (idx, strat) in ControlStrategy.allCases.enumerated() {
            let item = makeContextItem(title: "策略：\(strat.shortTitle)", action: #selector(ctxSelectStrategy(_:)), tag: idx)
            item.state = (strategy == strat) ? .on : .off
            contextMenu.addItem(item)
        }

        contextMenu.addItem(.separator())

        for preset in BatteryLimitPreset.allCases {
            let item = makeContextItem(title: "限充：\(preset.shortTitle)（\(preset.subtitle)）", action: #selector(ctxSelectBatteryPreset(_:)), tag: preset.rawValue)
            item.state = (battery.limitStopSoc == preset.rawValue) ? .on : .off
            contextMenu.addItem(item)
        }

        contextMenu.addItem(.separator())
        contextMenu.addItem(makeContextItem(title: "复制诊断快照", action: #selector(ctxCopySnapshot)))
        contextMenu.addItem(makeContextItem(title: "关于、更新与开源致谢…", action: #selector(ctxOpenAbout)))
        contextMenu.addItem(makeContextItem(title: "退出控制台", action: #selector(ctxQuitApp), keyEquivalent: "q"))
    }

    private func makeContextItem(title: String, action: Selector, keyEquivalent: String = "", tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.tag = tag
        return item
    }

    @objc private func ctxToggleDetachedWindow() { handleToggleDetachedWindow() }
    @objc private func ctxOpenCustomize() {
        store.isCustomizeMode = true
        openDetachedWindow(relativeTo: statusItem.button)
    }
    @objc private func ctxToggleQuickControlById(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            handleToggleQuickControl(id: id)
        }
    }
    @objc private func ctxToggleQuickCool() { handleToggleQuickCool() }
    @objc private func ctxCopySnapshot() { handleCopyDiagnosticSnapshot() }
    @objc private func ctxOpenAbout() { handleOpenAboutAndUpdates(triggerCheck: false) }
    @objc private func ctxQuitApp() { handleQuitApp() }

    @objc private func ctxSelectStrategy(_ sender: NSMenuItem) {
        let all = ControlStrategy.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        handleSelectStrategy(all[sender.tag])
    }

    @objc private func ctxSelectBatteryPreset(_ sender: NSMenuItem) {
        guard let preset = BatteryLimitPreset(rawValue: sender.tag) else { return }
        handleSelectBatteryPreset(preset)
    }

    @objc private func ctxToggleAudioBypass() {
        handleToggleAudioBypass(enabled: audio.config.bypass)
    }

    @objc private func ctxSelectAudioPreset(_ sender: NSMenuItem) {
        let all = AudioDspPreset.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        handleSelectAudioPreset(all[sender.tag])
    }

    @objc private func ctxToggleMicMute() { handleToggleMicMute() }
    @objc private func ctxSelectMicNoiseReduced() { handleSelectDefaultMic(useNoiseReduced: true) }
    @objc private func ctxSelectMicRaw() { handleSelectDefaultMic(useNoiseReduced: false) }
    @objc private func ctxSelectMicPreset(_ sender: NSMenuItem) {
        let all = MicNoisePreset.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        handleSelectMicPreset(all[sender.tag])
    }

    // MARK: - 双速节拍遥测采集、策略推进与曲线记录

    private func computeRequiredSystemMask() -> SystemDetailSampleMask {
        if store.isUIVisible {
            var mask: SystemDetailSampleMask = [.cpu, .memory, .storage, .display]
            if store.isOverviewDetailsExpanded {
                mask.formUnion([.loadAvg, .swapAndPressure])
            }
            return mask
        }
        var bgMask: SystemDetailSampleMask = []
        if preferences.menuBar.showCpuPercent { bgMask.insert(.cpu) }
        if preferences.menuBar.showMemoryPercent { bgMask.insert(.memory) }
        return bgMask
    }

    private func handleSamplingTick() {
        guard !isDisplayOrSessionSuspended else { return }
        tickCounter += 1

        let uiVisible = store.isUIVisible
        let needsDiag = uiVisible || capture != nil
        let needsControlTick = (strategy == .autoQuiet && isAutoQuietActive) || ecBoostOverlay != .none

        let snap = bridge.isDemoMode ? bridge.makeDemoCpuLoadSnapshot() : cpuSampler.sample()
        cpuSnapshot = snap

        let sysMask = computeRequiredSystemMask()
        if !sysMask.isEmpty {
            systemOverview = bridge.isDemoMode
                ? systemMetrics.sampleDemo(tick: tickCounter, avgBusyPct: snap.avgBusyPct)
                : systemMetrics.sample(mask: sysMask)
        }

        var latestThermal = bridge.readThermalTelemetry(includeDiagnostics: needsDiag)
        thermal = latestThermal

        if uiVisible || preferences.menuBar.showNetwork {
            network = bridge.readNetworkTelemetry(includeAddressDetail: uiVisible && store.isOverviewDetailsExpanded)
        }

        var didChangeControl = false
        if strategy == .autoQuiet && isAutoQuietActive {
            if let nextStage = autoGovernor.evaluate(
                cpu: snap,
                maxTempC: latestThermal.maxTempC,
                tsensValid: latestThermal.tsensValid
            ) {
                let errs = bridge.applyAutoStage(nextStage)
                lastErrorMessage = errs.isEmpty ? nil : "自适应切换异常: \(errs.joined(separator: ", "))"
                didChangeControl = true
            }
        }

        if evaluateEcBoostOverlayOneSecond(latestThermal: latestThermal) {
            didChangeControl = true
        }

        // 低频周期下每拍读取电池，高频 1Hz 下每 2 拍读取电池与音频
        let batteryMod = currentTimerInterval >= 2.0 ? 1 : 2
        if didChangeControl || tickCounter % batteryMod == 0 || bridge.isDemoMode {
            battery = bridge.readBatteryTelemetry()
            if uiVisible || didChangeControl {
                let preserveCfg = (Date().timeIntervalSince(lastAudioWriteAt) < 1.2) ? audio.config : nil
                audio = bridge.readAudioDspTelemetry(preserveConfig: preserveCfg)
            }
            if didChangeControl {
                latestThermal = bridge.readThermalTelemetry(includeDiagnostics: needsDiag)
                thermal = latestThermal
            }
            healCpuFreqIfNeeded()
        }

        updateNativeBatteryGpuPolicy()

        if uiVisible || preferences.menuBar.powerMode != .none || capture != nil || needsControlTick {
            thermal.pld = bridge.nextPLD()
            cpuPower = powerEstimator.recordSample(
                thermal: thermal,
                battery: battery,
                cpuSnapshot: cpuSnapshot,
                isDemoMode: bridge.isDemoMode
            )
        }

        if capture != nil {
            thermal.counters = bridge.captureCounters()
            capture?.append(strategy: strategy, battery: battery, thermal: thermal, power: cpuPower)
            if capture?.remaining == 0 {
                finishCapture()
            }
        }

        if didChangeControl {
            reconcileSamplingTimer()
            quickControls.refreshPinnedMenuBarAppearances()
        }

        updateStatusBarAppearance()
        if uiVisible {
            pushStateToStore()
        }
    }

    private func healCpuFreqIfNeeded() {
        if strategy == .autoQuiet && isAutoQuietActive {
            if !autoGovernor.stage.matches(telemetry: thermal) {
                _ = bridge.applyAutoStage(autoGovernor.stage)
                thermal = bridge.readThermalTelemetry(includeDiagnostics: store.isUIVisible)
            }
        } else if strategy == .manual,
                  defaults.string(forKey: PrefKeys.savedThermalProfile) == ThermalProfilePreset.quiet.rawValue,
                  thermal.cpufreqGov == 0 && thermal.cpufreqKhz <= 850000 {
            _ = bridge.setFixedCpuFreq(khz: 1670400)
            thermal = bridge.readThermalTelemetry(includeDiagnostics: store.isUIVisible)
        }
    }

    private func updateNativeBatteryGpuPolicy() {
        guard strategy == .nativeSmart else {
            switch strategy {
            case .autoQuiet: policyStatus = autoGovernor.stage.rawValue
            case .monitorOnly: policyStatus = "不主动写入调频"
            case .manual: policyStatus = "手动参数生效中"
            case .nativeSmart: break
            }
            return
        }
        let onBattery = battery.powerSourceKnown && !battery.externalConnected
        guard lastOnBatteryState != onBattery || (!onBattery && bridge.gpuNeedsRestore && tickCounter % 10 == 0) else {
            return
        }
        lastOnBatteryState = onBattery
        policyStatus = bridge.applyBatteryGPU(onBattery)
    }

    private func savedPolicyEcMode() -> EcFanMode {
        let raw = Int32(defaults.integer(forKey: PrefKeys.savedEcFanMode))
        return EcFanMode(rawValue: raw) ?? .quiet
    }

    private func cancelEcBoostOverlay(restoreHardware: Bool) {
        let wasActive = (ecBoostOverlay != .none)
        let targetMode = ecBoostRestoreMode
        ecBoostOverlay = .none
        ecBoostElapsedSec = 0
        ecBoostS0CoolSec = 0
        autoEcHotStreak = 0
        if wasActive && restoreHardware {
            _ = bridge.setEcFanMode(targetMode)
        }
    }

    private func evaluateEcBoostOverlayOneSecond(latestThermal t: ThermalTelemetry) -> Bool {
        if autoEcCooldownSec > 0 {
            autoEcCooldownSec -= 1
        }

        switch ecBoostOverlay {
        case .manualQuickCool:
            ecBoostElapsedSec += 1
            let reachedCoolTarget = (t.ecTempC >= 0 && t.ecTempC <= 45)
            let alreadyStopped = (t.ecFanRpm == 0)
            let timedOut = (ecBoostElapsedSec >= manualQuickCoolMaxSec)
            if (ecBoostElapsedSec >= manualQuickCoolMinSec && (reachedCoolTarget || alreadyStopped)) || timedOut {
                cancelEcBoostOverlay(restoreHardware: true)
                return true
            }
            return false

        case .autoThermalAssist:
            ecBoostElapsedSec += 1
            if strategy != .autoQuiet || !isAutoQuietActive || !autoEcThermalAssistEnabled {
                cancelEcBoostOverlay(restoreHardware: true)
                return true
            }

            let isCoolIdle = (autoGovernor.stage == .s0Quiet) && (!t.tsensValid || t.maxTempC < 72.0)
            if isCoolIdle {
                ecBoostS0CoolSec += 1
            } else {
                ecBoostS0CoolSec = 0
            }

            if ecBoostElapsedSec >= 8 && isCoolIdle {
                let reachedQuietStop = (t.ecTempC >= 0 && t.ecTempC <= 46)
                let coolTimeCapHit = (ecBoostS0CoolSec >= autoEcAssistS0CoolMaxSec) && (!t.tsensValid || t.maxTempC < 65.0)
                if reachedQuietStop || coolTimeCapHit {
                    cancelEcBoostOverlay(restoreHardware: true)
                    autoEcCooldownSec = 20
                    return true
                }
            }
            return false

        case .none:
            guard strategy == .autoQuiet,
                  isAutoQuietActive,
                  autoEcThermalAssistEnabled,
                  t.ecModeRaw >= 0,
                  savedPolicyEcMode() == .quiet,
                  EcFanMode(rawValue: Int32(t.ecModeRaw)) == .quiet else {
                autoEcHotStreak = 0
                return false
            }

            let isHot = (t.tsensValid && t.maxTempC >= 82.0 && autoGovernor.stage != .s0Quiet) || (t.ecTempC >= 58)
            let isUrgentHot = (t.tsensValid && t.maxTempC >= 86.0) || (t.ecTempC >= 60)
            if isHot && (autoEcCooldownSec == 0 || isUrgentHot) {
                autoEcHotStreak += 1
            } else {
                autoEcHotStreak = 0
            }

            if autoEcHotStreak >= 3 {
                ecBoostRestoreMode = .quiet
                ecBoostOverlay = .autoThermalAssist
                ecBoostElapsedSec = 0
                ecBoostS0CoolSec = 0
                autoEcHotStreak = 0
                if !bridge.setEcFanMode(.performance) {
                    ecBoostOverlay = .none
                    lastErrorMessage = "高温自动联动 EC 0x15 写入失败"
                }
                return true
            }
            return false
        }
    }

    private func refreshAllTelemetry(recordPowerPoint: Bool = false) {
        battery = bridge.readBatteryTelemetry()
        thermal = bridge.readThermalTelemetry(includeDiagnostics: true)
        network = bridge.readNetworkTelemetry(includeAddressDetail: true)
        systemOverview = bridge.isDemoMode
            ? systemMetrics.sampleDemo(tick: max(1, tickCounter), avgBusyPct: cpuSnapshot.avgBusyPct)
            : systemMetrics.sample(mask: .all)
        bootSwitchState = bootSwitchManager.probeState()
        let preserveCfg = (Date().timeIntervalSince(lastAudioWriteAt) < 1.2) ? audio.config : nil
        audio = bridge.readAudioDspTelemetry(preserveConfig: preserveCfg)
        healCpuFreqIfNeeded()
        updateNativeBatteryGpuPolicy()

        if recordPowerPoint {
            thermal.pld = bridge.nextPLD()
            cpuPower = powerEstimator.recordSample(
                thermal: thermal,
                battery: battery,
                cpuSnapshot: cpuSnapshot,
                isDemoMode: bridge.isDemoMode
            )
        } else {
            cpuPower = powerEstimator.latestSnapshot
        }

        quickControls.refreshPinnedMenuBarAppearances()
        updateStatusBarAppearance()
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    private func currentMatchedProfile() -> ThermalProfilePreset? {
        if strategy == .autoQuiet && isAutoQuietActive {
            return .autoQuiet
        }
        return ThermalProfilePreset.match(telemetry: thermal)
    }

    private func pushStateToStore() {
        store.strategy = strategy
        store.policyStatus = policyStatus
        store.isRecordingCapture = (capture != nil)
        store.captureRemainingSec = capture?.remaining ?? 0
        if let activeCapture = capture {
            store.captureStatus = "正在采集 30 列 CSV（已录 \(activeCapture.recordedCount) 行 · 剩 \(activeCapture.remaining)s）"
        }
        store.battery = battery
        store.thermal = thermal
        store.audio = audio
        store.network = network
        store.systemOverview = systemOverview
        store.preferences = preferences
        store.quickControls = quickControls.snapshots(placements: preferences.quickControlPlacements)
        store.allQuickControls = quickControls.allControlDefinitions()
        store.bootSwitch = bootSwitchState
        store.updateStatus = updateChecker.status
        store.cpuSnapshot = cpuSnapshot
        store.cpuPower = cpuPower
        store.powerHistory = powerEstimator.samples(for: store.selectedWindow)
        store.powerStats = powerEstimator.stats(for: store.selectedWindow)
        store.isAutoQuietActive = isAutoQuietActive
        store.autoStage = autoGovernor.stage
        store.matchedProfile = currentMatchedProfile()
        store.ecBoostOverlay = ecBoostOverlay
        store.ecBoostElapsedSec = ecBoostElapsedSec
        store.ecBoostMaxSec = manualQuickCoolMaxSec
        store.autoEcThermalAssistEnabled = autoEcThermalAssistEnabled
        store.displayStyle = currentDisplayStyle
        store.showNetSpeedInMenuBar = preferences.menuBar.showNetwork
        store.autoRestoreOnLaunch = autoRestoreOnLaunch
        store.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        store.isAlwaysOnTop = isAlwaysOnTop
        store.lastErrorMessage = lastErrorMessage
    }

    private func updateStatusBarAppearance() {
        guard statusItem != nil, let button = statusItem.button else { return }

        let isDarkBar = Self.isDarkAppearance(button.effectiveAppearance)
        lastObservedIsDarkBar = isDarkBar

        let input = MenuBarRenderInput(
            flags: preferences.menuBar,
            isDarkBar: isDarkBar,
            isRecordingCapture: capture != nil,
            battery: battery,
            thermal: thermal,
            cpuPower: cpuPower,
            systemOverview: systemOverview,
            network: network,
            ecBoostOverlay: ecBoostOverlay
        )

        isUpdatingStatusBar = true
        defer { isUpdatingStatusBar = false }

        if let rendered = menuBarRenderer.renderIfNeeded(input: input) {
            if !button.attributedTitle.string.isEmpty {
                button.attributedTitle = NSAttributedString(string: "")
            }
            if button.imagePosition != .imageOnly {
                button.imagePosition = .imageOnly
            }
            button.image = rendered.image
        } else if network.isMenuBarIdle && !store.isUIVisible {
            // 静止桌面 0 变帧跳过 toolTip 刷新，彻底不惊动 GPU Slumber
            return
        }

        let tempText = thermal.tsensValid ? String(format: "%.0f°C", thermal.maxTempC) : "--°C"
        let fanText = thermal.ecFanRpm >= 0 ? "\(thermal.ecFanRpm)" : "--"
        let cpuPowerText = String(format: "%.1fW", cpuPower.totalWatts)
        let currentSigned = formatSignedMa(battery.instantAmperageMa)
        let sysTip = cpuPower.batterySystemWatts.map { String(format: " | 整机 %.1fW", $0) } ?? ""
        let memTip = systemOverview.memory.valid
            ? String(format: " | 内存 %.0f%%", systemOverview.memory.usedPercent)
            : ""
        let netIfaceLabel = network.isConnected ? (network.activeInterface.isEmpty ? "物理网卡" : network.activeInterface) : "无连接"
        let netTip = " | 网络(\(netIfaceLabel)) ↓\(NetworkSpeedFormatter.detailedRate(network.rxBytesPerSec)) ↑\(NetworkSpeedFormatter.detailedRate(network.txBytesPerSec))"
        let rateTip = String(format: " | 刷新 %.0fs", max(1.0, currentTimerInterval))
        let newToolTip = "策略: \(strategy.shortTitle) | 电量 \(battery.percent)% | CPU \(cpuPowerText)\(sysTip)\(memTip) | \(battery.stateLabel) \(currentSigned) | SoC \(tempText) | 风扇 \(fanText) RPM\(netTip)\(rateTip)\n左键打开/收起控制面板 · 右键快捷菜单"
        if button.toolTip != newToolTip {
            button.toolTip = newToolTip
        }
    }

    // MARK: - DashboardActionDelegate 交互处理

    func handleSelectStrategy(_ newStrategy: ControlStrategy) {
        guard strategy != newStrategy else { return }
        cancelPendingWakeVerify()

        if strategy == .nativeSmart {
            policyStatus = bridge.applyBatteryGPU(false)
            if bridge.gpuNeedsRestore {
                lastErrorMessage = policyStatus
                pushStateToStore()
                return
            }
        }

        if ecBoostOverlay == .autoThermalAssist && newStrategy != .autoQuiet {
            cancelEcBoostOverlay(restoreHardware: true)
        }

        strategy = newStrategy
        defaults.set(strategy.rawValue, forKey: PrefKeys.strategy)
        lastOnBatteryState = nil
        lastErrorMessage = nil

        switch newStrategy {
        case .nativeSmart:
            isAutoQuietActive = false
            if thermal.cpufreqGov != 3 {
                _ = bridge.setSysctlInt("debug.x1e_cpufreq_gov", value: 3)
            }
        case .autoQuiet:
            isAutoQuietActive = true
            autoGovernor.resetToQuiet()
            cpuSampler.reset()
            defaults.set(ThermalProfilePreset.autoQuiet.rawValue, forKey: PrefKeys.savedThermalProfile)
            defaults.set(Int(EcFanMode.quiet.rawValue), forKey: PrefKeys.savedEcFanMode)
            let errs = bridge.applyThermalProfile(.autoQuiet)
            if !errs.isEmpty {
                lastErrorMessage = "切换静音自适应部分参数失败: \(errs.joined(separator: ", "))"
            }
        case .monitorOnly, .manual:
            isAutoQuietActive = false
        }

        reconcileSamplingTimer()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleRestoreNativeGov() {
        let ok = bridge.setSysctlInt("debug.x1e_cpufreq_gov", value: 3)
        lastErrorMessage = ok ? nil : "恢复内核动态调频 gov=3 失败"
        lastOnBatteryState = nil
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleCapturePower(minutes: Int) {
        if capture != nil {
            finishCapture()
            reconcileSamplingTimer()
            pushStateToStore()
            updateStatusBarAppearance()
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Yoga7x-power-\(Int(Date().timeIntervalSince1970)).csv"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.captureURL = url
            self.capture = PowerCapture(minutes: minutes)
            self.store.captureStatus = "已开始录制 \(minutes) 分钟 CSV…"
            self.reconcileSamplingTimer()
            self.pushStateToStore()
            self.updateStatusBarAppearance()
        }
    }

    private func finishCapture() {
        guard let recording = capture, let url = captureURL else { return }
        do {
            try (recording.rows.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            store.captureStatus = "\(recording.summary)（已保存）"
        } catch {
            lastErrorMessage = "CSV 保存失败: \(error.localizedDescription)"
            store.captureStatus = "CSV 保存失败"
        }
        capture = nil
        captureURL = nil
        store.isRecordingCapture = false
        store.captureRemainingSec = 0
    }

    func handleSelectBatteryPreset(_ preset: BatteryLimitPreset) {
        lastErrorMessage = nil
        defaults.set(preset.rawValue, forKey: PrefKeys.savedBatteryLimit)
        store.isApplyingBatteryLimit = true

        bridge.applyBatteryLimit(preset) { [weak self] res in
            guard let self = self else { return }
            self.store.isApplyingBatteryLimit = false
            switch res {
            case .success:
                self.lastErrorMessage = nil
                self.refreshAllTelemetry(recordPowerPoint: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    self.refreshAllTelemetry(recordPowerPoint: false)
                }
            case .failure(let err):
                self.lastErrorMessage = err.localizedDescription
                self.refreshAllTelemetry(recordPowerPoint: false)
                self.showAlert(title: "设置充电上限失败", message: err.localizedDescription)
            }
        }
    }

    func handleSelectThermalProfile(_ profile: ThermalProfilePreset) {
        cancelPendingWakeVerify()
        cancelEcBoostOverlay(restoreHardware: false)

        if strategy == .nativeSmart {
            _ = bridge.applyBatteryGPU(false)
            lastOnBatteryState = nil
        }

        defaults.set(profile.rawValue, forKey: PrefKeys.savedThermalProfile)
        defaults.set(Int(profile.pairedEcMode.rawValue), forKey: PrefKeys.savedEcFanMode)

        if profile == .autoQuiet {
            strategy = .autoQuiet
            defaults.set(strategy.rawValue, forKey: PrefKeys.strategy)
            isAutoQuietActive = true
            autoGovernor.resetToQuiet()
            cpuSampler.reset()
        } else {
            strategy = .manual
            defaults.set(strategy.rawValue, forKey: PrefKeys.strategy)
            isAutoQuietActive = false
        }

        let errs = bridge.applyThermalProfile(profile)
        lastErrorMessage = errs.isEmpty ? nil : "部分参数写入失败: \(errs.joined(separator: ", "))"
        reconcileSamplingTimer()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleSelectEcFanMode(_ mode: EcFanMode) {
        cancelEcBoostOverlay(restoreHardware: false)
        defaults.set(Int(mode.rawValue), forKey: PrefKeys.savedEcFanMode)
        let ok = bridge.setEcFanMode(mode)
        lastErrorMessage = ok ? nil : "EC 固件档位 \(mode.hexLabel) 写入失败"
        reconcileSamplingTimer()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleQuickCool() {
        if ecBoostOverlay == .manualQuickCool {
            cancelEcBoostOverlay(restoreHardware: true)
            lastErrorMessage = nil
            reconcileSamplingTimer()
            refreshAllTelemetry(recordPowerPoint: false)
            return
        }

        let t = bridge.readThermalTelemetry(includeDiagnostics: false)
        guard t.ecModeRaw >= 0 else {
            lastErrorMessage = "当前内核未接入 EC 温控切换接口"
            refreshAllTelemetry(recordPowerPoint: false)
            return
        }
        if t.ecFanRpm == 0 && t.ecTempC >= 0 && t.ecTempC <= 45 && EcFanMode(rawValue: Int32(t.ecModeRaw)) == .quiet {
            lastErrorMessage = nil
            refreshAllTelemetry(recordPowerPoint: false)
            return
        }

        let restoreTarget = (ecBoostOverlay == .autoThermalAssist) ? ecBoostRestoreMode : savedPolicyEcMode()
        ecBoostRestoreMode = (restoreTarget == .performance) ? .quiet : restoreTarget
        ecBoostOverlay = .manualQuickCool
        ecBoostElapsedSec = 0
        ecBoostS0CoolSec = 0
        autoEcHotStreak = 0

        let ok = bridge.setEcFanMode(.performance)
        if !ok {
            ecBoostOverlay = .none
            lastErrorMessage = "启动速冷失败：写入 EC 0x15 失败"
        } else {
            lastErrorMessage = nil
        }
        reconcileSamplingTimer()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleAutoEcAssist() {
        autoEcThermalAssistEnabled.toggle()
        if !autoEcThermalAssistEnabled && ecBoostOverlay == .autoThermalAssist {
            cancelEcBoostOverlay(restoreHardware: true)
        }
        reconcileSamplingTimer()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleGpuSlumber() {
        let next: Int32 = (thermal.gpuSlumberMode > 0) ? 0 : 1
        applySingleSysctl("debug.x1e_gpu_slumber", value: next)
    }

    func handleToggleInputBoostOff() {
        yieldControlToManual()
        let next: Int32 = (thermal.inputBoost == 0) ? 1 : 0
        applySingleSysctl("debug.x1e_input_boost", value: next)
    }

    func handleToggleDdrFloorOff() {
        yieldControlToManual()
        let next: Int32 = (thermal.ddrBwFloor == 0) ? 1 : 0
        applySingleSysctl("debug.x1e_ddr_bw_floor", value: next)
    }

    func handleSelectCpuMode(tag: Int) {
        yieldControlToManual()
        let ok: Bool
        if tag < 0 {
            ok = bridge.setSysctlInt("debug.x1e_cpufreq_gov", value: Int32(-tag))
        } else {
            ok = bridge.setFixedCpuFreq(khz: Int32(tag))
        }
        lastErrorMessage = ok ? nil : "CPU 调频写入失败"
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleSelectThermalLimitC(_ tempC: Int) {
        yieldControlToManual()
        applySingleSysctl("debug.x1e_thermal_limit_c", value: Int32(tempC))
    }

    func handleSelectDisplayStyle(_ style: StatusBarDisplayStyle) {
        currentDisplayStyle = style
        preferences.applyLegacyDisplayStyle(style)
        preferences.save(to: defaults)
        menuBarRenderer.invalidate()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleShowNetSpeedInMenuBar() {
        preferences.menuBar.showNetwork.toggle()
        preferences.save(to: defaults)
        menuBarRenderer.invalidate()
        updateStatusBarAppearance()
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    func handleToggleAutoRestore() {
        autoRestoreOnLaunch.toggle()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = "自启设置失败: \(error.localizedDescription)"
            showAlert(title: "开机自启切换失败", message: error.localizedDescription)
        }
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleDetachedWindow() {
        toggleDetachedWindow(relativeTo: statusItem.button)
    }

    func handleToggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        detachedPanel?.level = isAlwaysOnTop ? .floating : .normal
        store.isAlwaysOnTop = isAlwaysOnTop
    }

    func handleCopyDiagnosticSnapshot() {
        refreshAllTelemetry(recordPowerPoint: false)
        let autoDesc = (strategy == .autoQuiet && isAutoQuietActive)
            ? "开启 (\(autoGovernor.stage.rawValue))"
            : "关闭（\(strategy.shortTitle)）"
        let assistDesc: String
        switch ecBoostOverlay {
        case .manualQuickCool:
            assistDesc = "一键速冷中 (已吹 \(ecBoostElapsedSec)s / 回切 \(ecBoostRestoreMode.hexLabel))"
        case .autoThermalAssist:
            assistDesc = "高温自动联动 0x15 排热中 (已吹 \(ecBoostElapsedSec)s / S0吹冷 \(ecBoostS0CoolSec)s)"
        case .none:
            assistDesc = autoEcThermalAssistEnabled ? "高温自动联动=开（待命）" : "高温自动联动=关"
        }
        let stats = powerEstimator.stats(for: store.selectedWindow)
        let text = bridge.buildDiagnosticSnapshot(
            strategy: strategy,
            policyNote: policyStatus.isEmpty ? strategy.description : policyStatus,
            battery: battery,
            thermal: thermal,
            power: cpuPower,
            powerStats: stats,
            autoModeNote: autoDesc,
            ecAssistNote: assistDesc,
            cpuSnapshot: cpuSnapshot,
            network: network,
            systemOverview: systemOverview
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.showCopiedFeedback()
    }

    func handleManualRefresh() {
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleClearError() {
        lastErrorMessage = nil
        store.lastErrorMessage = nil
    }

    func handleQuitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - v2.0 新增交互：内联自定义、快捷开关、多系统 Mailbox、开源致谢与更新

    func handleUpdatePreferences(_ next: ControlBarPreferences) {
        let menuChanged = (next.menuBar != preferences.menuBar)
        let intervalChanged = (next.refreshInterval != preferences.refreshInterval)
        let pinsChanged = (next.quickControlPlacements != preferences.quickControlPlacements)

        preferences = next
        preferences.save(to: defaults)
        store.preferences = next

        if menuChanged {
            menuBarRenderer.invalidate()
            updateStatusBarAppearance()
        }
        if pinsChanged {
            quickControls.syncPinnedMenuBarItems(placements: next.quickControlPlacements)
        }
        if intervalChanged {
            reconcileSamplingTimer()
        }
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    func handleResetPreferencesToDefault() {
        let fresh = ControlBarPreferences()
        handleUpdatePreferences(fresh)
        store.isOverviewDetailsExpanded = fresh.defaultExpandOverviewDetails
    }

    func handleToggleQuickControl(id: String) {
        quickControls.toggle(id: id)
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    func handleRequestBootSwitch(_ target: BootSwitchTarget) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "切换到「\(target.label)」"
        alert.informativeText = "将通过纯应用层 UniXNU iSC Boot Mailbox（X1EMBOX1）写入一次性启动请求，不会修改 ESP 分区或 unixnu.toml。\n\n你可以选择立即温和重启，或仅预设下次启动项。"
        alert.addButton(withTitle: "立即重启并切换")
        alert.addButton(withTitle: "仅设为下次启动")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        let resp = alert.runModal()
        guard resp == .alertFirstButtonReturn || resp == .alertSecondButtonReturn else { return }

        let restartNow = (resp == .alertFirstButtonReturn)
        switch bootSwitchManager.requestBootOnce(target: target, restartNow: restartNow) {
        case .success(let newState):
            bootSwitchState = newState
            lastErrorMessage = nil
            pushStateToStore()
        case .failure(let err):
            lastErrorMessage = err.localizedDescription
            pushStateToStore()
            showAlert(title: "写入启动切换失败", message: err.localizedDescription)
        }
    }

    func handleCancelPendingBootSwitch() {
        switch bootSwitchManager.cancelPendingBoot() {
        case .success(let newState):
            bootSwitchState = newState
            lastErrorMessage = nil
            pushStateToStore()
        case .failure(let err):
            lastErrorMessage = err.localizedDescription
            pushStateToStore()
            showAlert(title: "取消下次启动项失败", message: err.localizedDescription)
        }
    }

    func handleOpenAboutAndUpdates(triggerCheck: Bool) {
        updateChecker.showAboutAndUpdatesWindow(triggerCheck: triggerCheck)
    }

    func handleToggleCustomizeMode() {
        store.isCustomizeMode.toggle()
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    func handleToggleOverviewDetailsExpanded() {
        store.isOverviewDetailsExpanded.toggle()
        if store.isOverviewDetailsExpanded {
            refreshAllTelemetry(recordPowerPoint: false)
        }
    }

    // MARK: - 仿 SoundSource 四扬声器音效工坊控制（0.15s 免密码实时热切）

    private func persistAudioConfig(_ next: AudioStudioConfig, debounce: Bool) {
        audio.config = next
        store.audio.config = next
        lastAudioWriteAt = Date()
        audioSaveWorkItem?.cancel()
        quickControls.refreshPinnedMenuBarAppearances()

        let writeBlock = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.bridge.isDemoMode { return }
            do {
                try AudioConfigStore.shared.saveConfig(next)
                DispatchQueue.main.async {
                    self.lastErrorMessage = nil
                    self.store.lastErrorMessage = nil
                }
            } catch {
                DispatchQueue.main.async {
                    self.lastErrorMessage = "写入音效配置失败：\(error.localizedDescription)"
                    self.store.lastErrorMessage = self.lastErrorMessage
                }
            }
        }
        audioSaveWorkItem = writeBlock
        if debounce {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.06, execute: writeBlock)
        } else {
            DispatchQueue.global(qos: .userInitiated).async(execute: writeBlock)
        }
    }

    func handleSelectAudioPreset(_ preset: AudioDspPreset) {
        var next = preset.defaultConfig
        next.channelMap = audio.config.channelMap
        next.soloChannel = -1
        next.preserveMicSettings(from: audio.config)
        persistAudioConfig(next, debounce: false)
    }

    func handleToggleAudioBypass(enabled: Bool) {
        var next = audio.config
        next.bypass = !enabled
        persistAudioConfig(next, debounce: false)
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    func handleUpdateAudioConfig(_ config: AudioStudioConfig) {
        persistAudioConfig(config, debounce: true)
    }

    func handleResetAudioSolo() {
        var next = audio.config
        next.soloChannel = -1
        persistAudioConfig(next, debounce: false)
    }

    func handleSaveCustomAudioPreset(name: String) {
        var list = audio.customPresets
        if let idx = list.firstIndex(where: { $0.name == name }) {
            list[idx].config = audio.config
        } else {
            list.append(CustomAudioPreset(name: name, config: audio.config))
        }
        AudioConfigStore.shared.saveCustomPresets(list)
        audio.customPresets = list
        store.audio.customPresets = list
    }

    func handleApplyCustomAudioPreset(_ preset: CustomAudioPreset) {
        var next = preset.config
        next.channelMap = audio.config.channelMap
        next.soloChannel = -1
        next.preserveMicSettings(from: audio.config)
        persistAudioConfig(next, debounce: false)
    }

    func handleDeleteCustomAudioPreset(id: UUID) {
        let list = audio.customPresets.filter { $0.id != id }
        AudioConfigStore.shared.saveCustomPresets(list)
        audio.customPresets = list
        store.audio.customPresets = list
    }

    // MARK: - AI 降噪麦克风控制

    func handleSelectDefaultMic(useNoiseReduced: Bool) {
        let ok = bridge.setDefaultInputDevice(useNoiseReduced: useNoiseReduced)
        if !ok {
            lastErrorMessage = useNoiseReduced
                ? "未找到 AI 降噪麦（Yoga Slim 7x Mic），请确认已安装 X1EAudio.driver v2.2+"
                : "切换原始双麦失败"
            store.lastErrorMessage = lastErrorMessage
        } else {
            lastErrorMessage = nil
            store.lastErrorMessage = nil
        }
        audio.micDevice = bridge.readMicInputDeviceState()
        store.audio.micDevice = audio.micDevice
    }

    func handleToggleMicMute() {
        var next = audio.config
        next.micMute.toggle()
        persistAudioConfig(next, debounce: false)
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    func handleSelectMicPreset(_ preset: MicNoisePreset) {
        var next = audio.config
        next.micNsEnable = true
        next.micNsStrength = preset.strength
        next.micVadGate = preset.vadGate
        persistAudioConfig(next, debounce: false)
    }

    private func yieldControlToManual() {
        cancelPendingWakeVerify()
        if strategy == .nativeSmart {
            _ = bridge.applyBatteryGPU(false)
            lastOnBatteryState = nil
        }
        isAutoQuietActive = false
        if strategy != .manual {
            strategy = .manual
            defaults.set(strategy.rawValue, forKey: PrefKeys.strategy)
        }
        defaults.set("manual", forKey: PrefKeys.savedThermalProfile)
        reconcileSamplingTimer()
    }

    private func applySingleSysctl(_ key: String, value: Int32) {
        let ok = bridge.setSysctlInt(key, value: value)
        lastErrorMessage = ok ? nil : "写入 \(key)=\(value) 失败"
        refreshAllTelemetry(recordPowerPoint: false)
    }

    private func formatSignedMa(_ ma: Int) -> String {
        if ma > 0 { return "+\(ma) mA" }
        if ma < 0 { return "\(ma) mA" }
        return "0 mA"
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
