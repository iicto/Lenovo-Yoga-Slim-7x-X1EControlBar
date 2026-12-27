import AppKit
import ApplicationServices
import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt

// MARK: - Control Center 快捷开关抽象模型

/// 快捷开关实时状态
enum QuickControlState: Equatable {
    case off
    case on
    case needsAuthorization
}

/// 面向 SwiftUI 网格和自定义页的快捷开关快照
struct QuickControlSnapshot: Identifiable, Equatable {
    let id: String
    let label: String
    let subtitle: String
    let symbol: String
    let activeSymbol: String
    let state: QuickControlState
    let accentHex: String
}

// MARK: - 独立线程 CGEventTap 鼠标/触控板独立滚动反转引擎
// 灵感与底层隔离算法致谢 yzddmr6/ErhaiStatus (BSD-2-Clause-Patent) 与 Scroll Reverser

private enum ScrollDeviceKind: UInt8 {
    case unknown = 0
    case mouse = 1
    case trackpad = 2
}

private final class ScrollTapEngine {
    static let shared = ScrollTapEngine()

    private static let reverseMouseBit: UInt32 = 1 << 0
    private static let reverseTrackpadBit: UInt32 = 1 << 1
    // kIOHIDEventFieldScrollX / Y = IOHIDEventFieldBase(kIOHIDEventTypeScroll = 6) | 0, 1
    private static let hidFieldScrollX: UInt32 = (6 << 16) | 0
    private static let hidFieldScrollY: UInt32 = (6 << 16) | 1

    // 通过 dlsym 动态解析 CoreGraphics / IOKit 导出符号，零私有头文件依赖，若系统缺失则自动回退
    private typealias CopyIOHIDEventFn = @convention(c) (CGEvent) -> UnsafeMutableRawPointer?
    private typealias GetSenderIDFn = @convention(c) (UnsafeMutableRawPointer) -> UInt64
    private typealias GetFloatValueFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Double
    private typealias SetFloatValueFn = @convention(c) (UnsafeMutableRawPointer, UInt32, Double) -> Void

    private let copyIOHIDEvent: CopyIOHIDEventFn?
    private let getSenderID: GetSenderIDFn?
    private let getFloatValue: GetFloatValueFn?
    private let setFloatValue: SetFloatValueFn?

    private var lock = os_unfair_lock_s()
    private var reverseMask: UInt32 = 0
    private var tapPort: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var tapEverAllowed: Bool = false

    // 16 槽位 Sender ID 缓存（仅在 x1e-scroll-tap 专用线程访问，无需加锁）
    private var senderCache: [(sender: UInt64, kind: ScrollDeviceKind)] = Array(repeating: (0, .unknown), count: 16)
    private var senderCacheNext: Int = 0

    private init() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        if let sym = dlsym(rtldDefault, "CGEventCopyIOHIDEvent") {
            copyIOHIDEvent = unsafeBitCast(sym, to: CopyIOHIDEventFn.self)
        } else {
            copyIOHIDEvent = nil
        }
        if let sym = dlsym(rtldDefault, "IOHIDEventGetSenderID") {
            getSenderID = unsafeBitCast(sym, to: GetSenderIDFn.self)
        } else {
            getSenderID = nil
        }
        if let sym = dlsym(rtldDefault, "IOHIDEventGetFloatValue") {
            getFloatValue = unsafeBitCast(sym, to: GetFloatValueFn.self)
        } else {
            getFloatValue = nil
        }
        if let sym = dlsym(rtldDefault, "IOHIDEventSetFloatValue") {
            setFloatValue = unsafeBitCast(sym, to: SetFloatValueFn.self)
        } else {
            setFloatValue = nil
        }
    }

    var isInstalled: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return tapPort != nil
    }

    var isTrustedForTap: Bool {
        os_unfair_lock_lock(&lock)
        let allowed = tapEverAllowed
        os_unfair_lock_unlock(&lock)
        return allowed || AXIsProcessTrusted()
    }

    func update(reverseMouse: Bool, reverseTrackpad: Bool, promptIfNeeded: Bool) -> Bool {
        let nextMask: UInt32 = (reverseMouse ? Self.reverseMouseBit : 0) | (reverseTrackpad ? Self.reverseTrackpadBit : 0)
        os_unfair_lock_lock(&lock)
        reverseMask = nextMask
        os_unfair_lock_unlock(&lock)

        if nextMask == 0 {
            teardownTap()
            return true
        }
        if installTapIfNeeded() {
            return true
        }
        if promptIfNeeded {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        return false
    }

    func teardownTap() {
        os_unfair_lock_lock(&lock)
        reverseMask = 0
        let port = tapPort
        let rl = tapRunLoop
        tapPort = nil
        tapRunLoop = nil
        tapThread = nil
        os_unfair_lock_unlock(&lock)

        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let rl {
            CFRunLoopStop(rl)
        }
    }

    private func installTapIfNeeded() -> Bool {
        os_unfair_lock_lock(&lock)
        if tapPort != nil {
            os_unfair_lock_unlock(&lock)
            return true
        }
        os_unfair_lock_unlock(&lock)

        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.tapCallback,
            userInfo: selfPtr
        ) else {
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }

        os_unfair_lock_lock(&lock)
        tapPort = port
        tapEverAllowed = true
        os_unfair_lock_unlock(&lock)

        // 独立高优先级后台线程处理滚动事件，防止主线程刷新或弹窗卡顿系统滚轮
        let thread = Thread { [weak self] in
            guard let self else { return }
            let rl = CFRunLoopGetCurrent()
            os_unfair_lock_lock(&self.lock)
            self.tapRunLoop = rl
            os_unfair_lock_unlock(&self.lock)

            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
            CFRunLoopRemoveSource(rl, source, .commonModes)
        }
        thread.name = "x1e-scroll-tap"
        thread.qualityOfService = .userInteractive
        os_unfair_lock_lock(&lock)
        tapThread = thread
        os_unfair_lock_unlock(&lock)
        thread.start()
        return true
    }

    private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let engine = Unmanaged<ScrollTapEngine>.fromOpaque(userInfo).takeUnretainedValue()
        return engine.handleEvent(type: type, event: event)
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            os_unfair_lock_lock(&lock)
            let port = tapPort
            os_unfair_lock_unlock(&lock)
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .scrollWheel else {
            return Unmanaged.passUnretained(event)
        }

        os_unfair_lock_lock(&lock)
        let mask = reverseMask
        os_unfair_lock_unlock(&lock)
        guard mask != 0 else {
            return Unmanaged.passUnretained(event)
        }

        var hidRef: UnsafeMutableRawPointer? = nil
        var deviceKind: ScrollDeviceKind = .unknown

        if let copyFn = copyIOHIDEvent, let hid = copyFn(event) {
            hidRef = hid
            if let senderFn = getSenderID {
                let senderId = senderFn(hid)
                if senderId != 0 {
                    deviceKind = classifySenderOnTapThread(senderId)
                }
            }
        }
        defer {
            if let hid = hidRef {
                // CGEventCopyIOHIDEvent 遵守 CoreFoundation Copy 命名规则，使用后需主动释放
                Unmanaged<AnyObject>.fromOpaque(hid).release()
            }
        }

        if deviceKind == .unknown {
            let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
                || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
            deviceKind = (continuous && phase) ? .trackpad : .mouse
        }

        let targetBit = (deviceKind == .trackpad) ? Self.reverseTrackpadBit : Self.reverseMouseBit
        if (mask & targetBit) != 0 {
            let d1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            let d2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
            let f1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let f2 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let p1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            let p2 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)

            // 必须先写 Line Delta 再写 FixedPt 与 Point Delta（否则写 Line Delta 会覆写后两者）
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -d1)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: -d2)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -f1)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -f2)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -p1)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -p2)

            if let hid = hidRef, let getF = getFloatValue, let setF = setFloatValue {
                setF(hid, Self.hidFieldScrollX, -getF(hid, Self.hidFieldScrollX))
                setF(hid, Self.hidFieldScrollY, -getF(hid, Self.hidFieldScrollY))
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func classifySenderOnTapThread(_ senderId: UInt64) -> ScrollDeviceKind {
        for slot in senderCache where slot.sender == senderId && slot.sender != 0 {
            return slot.kind
        }
        var detected: ScrollDeviceKind = .unknown
        if let matching = IORegistryEntryIDMatching(senderId) {
            let svc = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            if svc != 0 {
                defer { IOObjectRelease(svc) }
                let accelType = IORegistryEntryCreateCFProperty(svc, "HIDScrollAccelerationType" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
                let isTrackpad = (accelType == "HIDTrackpadScrollAcceleration")
                    || Self.conformsUpward(service: svc, className: "AppleMultitouchTrackpadHIDEventDriver")
                detected = isTrackpad ? .trackpad : .mouse
            }
        }
        senderCache[senderCacheNext] = (senderId, detected)
        senderCacheNext = (senderCacheNext + 1) % senderCache.count
        return detected
    }

    private static func conformsUpward(service: io_registry_entry_t, className: String) -> Bool {
        var current: io_registry_entry_t = service
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }
        for _ in 0..<16 {
            if IOObjectConformsTo(current, className) != 0 {
                return true
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            if kr != KERN_SUCCESS || parent == 0 {
                break
            }
            IOObjectRelease(current)
            current = parent
        }
        return false
    }
}

// MARK: - 快捷控制中心管理器（6 枚核心开关 + 独立菜单栏钉选池）

final class QuickControlsManager: NSObject {
    static let allControlIds: [String] = [
        "keep-awake",
        "reverse-mouse",
        "reverse-trackpad",
        "quick-cool",
        "mic-mute",
        "audio-bypass"
    ]

    private enum PrefKeys {
        static let reverseMouseDesired = "x1e.v2.quick.reverseMouse"
        static let reverseTrackpadDesired = "x1e.v2.quick.reverseTrackpad"
    }

    /// 外部硬件状态回传闭包（由 AppController 注入，实现零耦合联动）
    var externalStateProvider: ((String) -> QuickControlState)?
    var externalSubtitleProvider: ((String) -> String)?
    var externalToggleHandler: ((String) -> Void)?
    var onStateChanged: (() -> Void)?

    private let defaults = UserDefaults.standard
    private let isDemoMode: Bool

    // 保持唤醒 IOPMAssertion
    private var keepAwakeAssertionId: IOPMAssertionID = 0
    private var demoKeepAwakeOn: Bool = false

    // 独立滚动反转用户期望状态
    private var reverseMouseDesired: Bool = false
    private var reverseTrackpadDesired: Bool = false

    // 钉在菜单栏的独立 NSStatusItem 池（按开关 ID 维护）
    private var pinnedItems: [String: NSStatusItem] = [:]
    private var currentPlacements: [String: QuickControlPlacement] = [:]
    private var trustObserver: NSObjectProtocol?

    init(isDemoMode: Bool) {
        self.isDemoMode = isDemoMode
        super.init()

        // 恢复用户持久化保存的滚轮反转偏好（不主动弹窗，仅当已获授权时静默挂载）
        self.reverseMouseDesired = defaults.bool(forKey: PrefKeys.reverseMouseDesired)
        self.reverseTrackpadDesired = defaults.bool(forKey: PrefKeys.reverseTrackpadDesired)

        if isDemoMode {
            // 演示模式预置一个直观的开启组合（保持唤醒 + 鼠标反向开启）方便视觉核对
            self.demoKeepAwakeOn = true
            self.reverseMouseDesired = true
            self.reverseTrackpadDesired = false
        } else {
            registerAccessibilityObserver()
            if reverseMouseDesired || reverseTrackpadDesired {
                _ = ScrollTapEngine.shared.update(
                    reverseMouse: reverseMouseDesired,
                    reverseTrackpad: reverseTrackpadDesired,
                    promptIfNeeded: false
                )
            }
        }
    }

    deinit {
        cleanupOnTermination()
    }

    /// 退出应用时彻底释放 IOPMAssertion、卸载 CGEventTap 并清理菜单栏钉选图标
    func cleanupOnTermination() {
        if let obs = trustObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            trustObserver = nil
        }
        if keepAwakeAssertionId != 0 {
            IOPMAssertionRelease(keepAwakeAssertionId)
            keepAwakeAssertionId = 0
        }
        ScrollTapEngine.shared.teardownTap()
        for (_, item) in pinnedItems {
            NSStatusBar.system.removeStatusItem(item)
        }
        pinnedItems.removeAll()
    }

    // MARK: - 状态查询与切换

    var isKeepAwakeActive: Bool {
        isDemoMode ? demoKeepAwakeOn : (keepAwakeAssertionId != 0)
    }

    func state(for id: String) -> QuickControlState {
        switch id {
        case "keep-awake":
            return isKeepAwakeActive ? .on : .off
        case "reverse-mouse":
            guard reverseMouseDesired else { return .off }
            if isDemoMode { return .on }
            return ScrollTapEngine.shared.isInstalled ? .on : .needsAuthorization
        case "reverse-trackpad":
            guard reverseTrackpadDesired else { return .off }
            if isDemoMode { return .on }
            return ScrollTapEngine.shared.isInstalled ? .on : .needsAuthorization
        default:
            return externalStateProvider?(id) ?? .off
        }
    }

    func toggle(id: String) {
        switch id {
        case "keep-awake":
            toggleKeepAwake()
        case "reverse-mouse":
            toggleScrollReverse(mouse: true)
        case "reverse-trackpad":
            toggleScrollReverse(mouse: false)
        default:
            externalToggleHandler?(id)
        }
        refreshPinnedMenuBarAppearances()
        onStateChanged?()
    }

    func snapshots(placements: [String: QuickControlPlacement]? = nil) -> [QuickControlSnapshot] {
        let all = Self.allControlIds.map { makeSnapshot(for: $0) }
        guard let placements else { return all }
        return all.filter { (placements[$0.id]?.showInPanel ?? true) }
    }

    func allControlDefinitions() -> [QuickControlSnapshot] {
        Self.allControlIds.map { makeSnapshot(for: $0) }
    }

    private func makeSnapshot(for id: String) -> QuickControlSnapshot {
        let st = state(for: id)
        switch id {
        case "keep-awake":
            return QuickControlSnapshot(
                id: id,
                label: "保持唤醒",
                subtitle: st == .on ? "已开启" : "未开启",
                symbol: "cup.and.saucer",
                activeSymbol: "cup.and.saucer.fill",
                state: st,
                accentHex: "#3EAAFF"
            )
        case "reverse-mouse":
            let sub = st == .needsAuthorization ? "需辅助权限" : (st == .on ? "独立滚轮" : "未开启")
            return QuickControlSnapshot(
                id: id,
                label: "鼠标反向",
                subtitle: sub,
                symbol: "computermouse",
                activeSymbol: "computermouse.fill",
                state: st,
                accentHex: "#30D158"
            )
        case "reverse-trackpad":
            let sub = st == .needsAuthorization ? "需辅助权限" : (st == .on ? "已反转" : "未开启")
            return QuickControlSnapshot(
                id: id,
                label: "触控板反向",
                subtitle: sub,
                symbol: "rectangle.and.hand.point.up.left",
                activeSymbol: "rectangle.and.hand.point.up.left.filled",
                state: st,
                accentHex: "#FF9F0A"
            )
        case "quick-cool":
            return QuickControlSnapshot(
                id: id,
                label: "一键速冷",
                subtitle: externalSubtitleProvider?(id) ?? (st == .on ? "强力降温" : "EC 静音"),
                symbol: "snowflake",
                activeSymbol: "snowflake",
                state: st,
                accentHex: "#64D2FF"
            )
        case "mic-mute":
            return QuickControlSnapshot(
                id: id,
                label: "全局闭麦",
                subtitle: externalSubtitleProvider?(id) ?? (st == .on ? "已闭麦" : "拾音正常"),
                symbol: "mic.fill",
                activeSymbol: "mic.slash.fill",
                state: st,
                accentHex: "#FF453A"
            )
        case "audio-bypass":
            return QuickControlSnapshot(
                id: id,
                label: "音效直通",
                subtitle: externalSubtitleProvider?(id) ?? (st == .on ? "硬件直通" : "DSP 生效"),
                symbol: "hifispeaker.2.fill",
                activeSymbol: "speaker.slash.fill",
                state: st,
                accentHex: "#BF5AF2"
            )
        default:
            return QuickControlSnapshot(
                id: id,
                label: id,
                subtitle: "",
                symbol: "circle",
                activeSymbol: "circle.fill",
                state: st,
                accentHex: "#3EAAFF"
            )
        }
    }

    // MARK: - 独立菜单栏钉选图标池同步

    func syncPinnedMenuBarItems(placements: [String: QuickControlPlacement]) {
        currentPlacements = placements
        let desiredIds = Set(Self.allControlIds.filter { placements[$0]?.pinToMenuBar == true })

        // 移除取消钉选的图标
        for id in Array(pinnedItems.keys) where !desiredIds.contains(id) {
            if let item = pinnedItems.removeValue(forKey: id) {
                NSStatusBar.system.removeStatusItem(item)
            }
        }

        // 为新钉选开关创建独立 NSStatusItem
        for id in Self.allControlIds where desiredIds.contains(id) && pinnedItems[id] == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let btn = item.button {
                btn.target = self
                btn.action = #selector(handlePinnedStatusItemClick(_:))
                btn.identifier = NSUserInterfaceItemIdentifier(id)
                btn.imagePosition = .imageOnly
            }
            pinnedItems[id] = item
        }

        refreshPinnedMenuBarAppearances()
    }

    func refreshPinnedMenuBarAppearances() {
        for (id, item) in pinnedItems {
            guard let btn = item.button else { continue }
            let snap = makeSnapshot(for: id)
            let symName = (snap.state == .on) ? snap.activeSymbol : snap.symbol
            if let img = NSImage(systemSymbolName: symName, accessibilityDescription: snap.label) {
                img.isTemplate = true
                btn.image = img
            }
            switch snap.state {
            case .on:
                btn.alphaValue = 1.0
                btn.toolTip = "\(snap.label)：已开启（点击关闭）"
            case .off:
                btn.alphaValue = 0.42
                btn.toolTip = "\(snap.label)：已关闭（点击开启）"
            case .needsAuthorization:
                btn.alphaValue = 0.72
                btn.toolTip = "\(snap.label)：需在系统设置 → 辅助功能中授权（点击重试）"
            }
        }
    }

    @objc private func handlePinnedStatusItemClick(_ sender: NSStatusBarButton) {
        guard let id = sender.identifier?.rawValue else { return }
        toggle(id: id)
    }

    // MARK: - 保持唤醒与滚轮反转内部逻辑

    private func toggleKeepAwake() {
        if isDemoMode {
            demoKeepAwakeOn.toggle()
            return
        }
        if keepAwakeAssertionId != 0 {
            IOPMAssertionRelease(keepAwakeAssertionId)
            keepAwakeAssertionId = 0
        } else {
            var assertionId: IOPMAssertionID = 0
            let kr = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "X1EControlBar 保持唤醒" as CFString,
                &assertionId
            )
            keepAwakeAssertionId = (kr == kIOReturnSuccess) ? assertionId : 0
        }
    }

    private func toggleScrollReverse(mouse: Bool) {
        if mouse {
            reverseMouseDesired.toggle()
            if !isDemoMode {
                defaults.set(reverseMouseDesired, forKey: PrefKeys.reverseMouseDesired)
            }
        } else {
            reverseTrackpadDesired.toggle()
            if !isDemoMode {
                defaults.set(reverseTrackpadDesired, forKey: PrefKeys.reverseTrackpadDesired)
            }
        }

        if isDemoMode { return }

        let needAny = reverseMouseDesired || reverseTrackpadDesired
        _ = ScrollTapEngine.shared.update(
            reverseMouse: reverseMouseDesired,
            reverseTrackpad: reverseTrackpadDesired,
            promptIfNeeded: needAny
        )
    }

    private func registerAccessibilityObserver() {
        trustObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            guard self.reverseMouseDesired || self.reverseTrackpadDesired else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                _ = ScrollTapEngine.shared.update(
                    reverseMouse: self.reverseMouseDesired,
                    reverseTrackpad: self.reverseTrackpadDesired,
                    promptIfNeeded: false
                )
                self.refreshPinnedMenuBarAppearances()
                self.onStateChanged?()
            }
        }
    }
}
