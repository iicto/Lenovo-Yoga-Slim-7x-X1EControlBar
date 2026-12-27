import Combine
import Foundation

/// 顶部三栏主导航标签（v2.0：系统概览 | 功耗与散热 | 音效工坊）
enum ControlBarTab: String, CaseIterable, Identifiable {
    case overview     = "系统概览"
    case powerThermal = "功耗与散热"
    case audio        = "音效工坊"
    var id: String { rawValue }
}

/// SwiftUI 仪表盘操作回调协议（与 AppController 解耦）
protocol DashboardActionDelegate: AnyObject {
    func handleSelectStrategy(_ strategy: ControlStrategy)
    func handleRestoreNativeGov()
    func handleToggleCapturePower(minutes: Int)
    func handleSelectBatteryPreset(_ preset: BatteryLimitPreset)
    func handleSelectThermalProfile(_ profile: ThermalProfilePreset)
    func handleSelectEcFanMode(_ mode: EcFanMode)
    func handleToggleQuickCool()
    func handleToggleAutoEcAssist()
    func handleToggleGpuSlumber()
    func handleToggleInputBoostOff()
    func handleToggleDdrFloorOff()
    func handleSelectCpuMode(tag: Int)
    func handleSelectThermalLimitC(_ tempC: Int)
    func handleSelectDisplayStyle(_ style: StatusBarDisplayStyle)
    func handleToggleShowNetSpeedInMenuBar()
    func handleToggleAutoRestore()
    func handleToggleLaunchAtLogin()
    func handleToggleDetachedWindow()
    func handleToggleAlwaysOnTop()
    func handleCopyDiagnosticSnapshot()
    func handleManualRefresh()
    func handleClearError()
    func handleQuitApp()

    // 仿 SoundSource 四扬声器 DSP 音效工坊操作
    func handleSelectAudioPreset(_ preset: AudioDspPreset)
    func handleToggleAudioBypass(enabled: Bool)
    func handleUpdateAudioConfig(_ config: AudioStudioConfig)
    func handleResetAudioSolo()
    func handleSaveCustomAudioPreset(name: String)
    func handleApplyCustomAudioPreset(_ preset: CustomAudioPreset)
    func handleDeleteCustomAudioPreset(id: UUID)

    // AI 降噪麦克风控制操作
    func handleSelectDefaultMic(useNoiseReduced: Bool)
    func handleToggleMicMute()
    func handleSelectMicPreset(_ preset: MicNoisePreset)

    // v2.0 新增：内联自定义偏好、快捷开关、多系统切换、关于与开源致谢
    func handleUpdatePreferences(_ prefs: ControlBarPreferences)
    func handleResetPreferencesToDefault()
    func handleToggleQuickControl(id: String)
    func handleRequestBootSwitch(_ target: BootSwitchTarget)
    func handleCancelPendingBootSwitch()
    func handleOpenAboutAndUpdates(triggerCheck: Bool)
    func handleToggleCustomizeMode()
    func handleToggleOverviewDetailsExpanded()
}

/// 面向 SwiftUI 仪表盘的响应式状态仓库
/// 仅在 Popover 或独立悬浮窗可见时推送更新，避免后台空闲时触发多余界面重绘
final class TelemetryStore: ObservableObject {
    weak var actionDelegate: DashboardActionDelegate?

    /// 界面可见性标志（Popover 打开或悬浮窗可见时为 true）
    var isUIVisible: Bool = false

    @Published var strategy: ControlStrategy = .nativeSmart
    @Published var policyStatus: String = ""
    @Published var isRecordingCapture: Bool = false
    @Published var captureRemainingSec: Int = 0
    @Published var captureStatus: String = ""

    @Published var battery = BatteryTelemetry()
    @Published var thermal = ThermalTelemetry()
    @Published var cpuSnapshot = CpuLoadSnapshot()
    @Published var cpuPower = CpuPowerSnapshot()
    @Published var powerHistory: [PowerHistorySample] = []
    @Published var powerStats = PowerWindowStats()
    @Published var audio = AudioDspTelemetry()
    @Published var network = NetworkTelemetry()
    @Published var systemOverview = SystemOverviewSnapshot()

    // v2.0 快捷控制中心、多系统切换、无痕更新与模块化偏好
    @Published var preferences = ControlBarPreferences()
    @Published var quickControls: [QuickControlSnapshot] = []
    @Published var allQuickControls: [QuickControlSnapshot] = []
    @Published var bootSwitch = BootSwitchState()
    @Published var updateStatus: UpdateCheckStatus = .idle
    @Published var effectiveSamplingIntervalSec: TimeInterval = 2.0

    // 顶部分段标签、内联自定义页与渐进式展开状态
    @Published var selectedTab: ControlBarTab = .overview
    @Published var isCustomizeMode: Bool = false
    @Published var isOverviewDetailsExpanded: Bool = false
    @Published var selectedAudioSubTab: AudioStudioSubTab = .speaker
    @Published var selectedWindow: PowerHistoryWindow = .oneMinute
    @Published var showBatterySystemOverlay: Bool = true

    // 控制策略状态
    @Published var isAutoQuietActive: Bool = false
    @Published var autoStage: AutoPerfStage = .s0Quiet
    @Published var matchedProfile: ThermalProfilePreset? = nil
    @Published var ecBoostOverlay: EcBoostOverlayKind = .none
    @Published var ecBoostElapsedSec: Int = 0
    @Published var ecBoostMaxSec: Int = 60
    @Published var autoEcThermalAssistEnabled: Bool = true

    // 偏好与界面反馈
    @Published var displayStyle: StatusBarDisplayStyle = .withSysPower
    @Published var showNetSpeedInMenuBar: Bool = true
    @Published var autoRestoreOnLaunch: Bool = true
    @Published var launchAtLoginEnabled: Bool = false
    @Published var isDetachedWindowOpen: Bool = false
    @Published var isAlwaysOnTop: Bool = true
    @Published var isApplyingBatteryLimit: Bool = false
    @Published var lastErrorMessage: String? = nil
    @Published var copiedToastVisible: Bool = false
    @Published var isDemoMode: Bool = false

    /// 供切换窗口时长时立即重新切分历史序列与统计值
    var historyProvider: ((PowerHistoryWindow) -> ([PowerHistorySample], PowerWindowStats))?

    func selectWindow(_ window: PowerHistoryWindow) {
        selectedWindow = window
        if let provider = historyProvider {
            let (samples, stats) = provider(window)
            powerHistory = samples
            powerStats = stats
        }
    }

    func showCopiedFeedback() {
        copiedToastVisible = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            self?.copiedToastVisible = false
        }
    }
}
