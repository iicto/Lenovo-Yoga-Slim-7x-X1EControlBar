import Darwin
import Foundation
import IOKit
import SystemConfiguration

// MARK: - 网络流量原始采样与实时遥测数据结构

/// 主活跃物理接口链路类型
enum NetworkLinkKind: String, Equatable {
    case none = "无连接"
    case wifi = "Wi-Fi"
    case ethernet = "以太网"
    case usb = "USB 网络"
    case cellular = "蜂窝网络"

    var symbolName: String {
        switch self {
        case .wifi: return "wifi"
        case .ethernet: return "network"
        case .usb: return "cable.connector"
        case .cellular: return "antenna.radiowaves.left.and.right"
        case .none: return "wifi.slash"
        }
    }
}

/// 单个网卡接口的原始累计字节快照（供真机读取与单元测试注入）
struct NetworkInterfaceCounter: Equatable {
    let name: String
    let isUpAndRunning: Bool
    let isLoopback: Bool
    let hasIPAddress: Bool
    let rxBytes: UInt64
    let txBytes: UInt64
    /// 是否来自 32-bit 计数器（true 时启用 32-bit 无符号回绕保护）
    let is32BitCounter: Bool
    let rxPackets: UInt64
    let txPackets: UInt64
    let errors: UInt64

    init(
        name: String,
        isUpAndRunning: Bool = true,
        isLoopback: Bool = false,
        hasIPAddress: Bool = true,
        rxBytes: UInt64,
        txBytes: UInt64,
        is32BitCounter: Bool = false,
        rxPackets: UInt64 = 0,
        txPackets: UInt64 = 0,
        errors: UInt64 = 0
    ) {
        self.name = name
        self.isUpAndRunning = isUpAndRunning
        self.isLoopback = isLoopback
        self.hasIPAddress = hasIPAddress
        self.rxBytes = rxBytes
        self.txBytes = txBytes
        self.is32BitCounter = is32BitCounter
        self.rxPackets = rxPackets
        self.txPackets = txPackets
        self.errors = errors
    }
}

/// 实时网络速率与本次开机累计流量遥测快照
struct NetworkTelemetry: Equatable {
    /// 实时下行速率（Bytes/s）
    var rxBytesPerSec: Double = 0
    /// 实时上行速率（Bytes/s）
    var txBytesPerSec: Double = 0
    /// 本次开机物理网卡累计下行字节数
    var totalRxBytes: UInt64 = 0
    /// 本次开机物理网卡累计上行字节数
    var totalTxBytes: UInt64 = 0
    /// 当前主活跃物理接口名（如 en0；断网时为空）
    var activeInterface: String = ""
    /// 是否存在处于连接/运行态的物理网卡
    var isConnected: Bool = false
    /// 本次采样是否已完成基线建立（首帧或唤醒首帧为 false）
    var hasValidDelta: Bool = false
    /// 主活跃接口类型（Wi-Fi / 以太网 / USB / 蜂窝）
    var primaryKind: NetworkLinkKind = .none
    /// 主活跃接口可路由 IPv4 地址（仅在展开详情时按需填充）
    var primaryIPv4: String = ""
    /// 累计收发报文与错误总数
    var totalRxPackets: UInt64 = 0
    var totalTxPackets: UInt64 = 0
    var totalErrors: UInt64 = 0
    /// 最近 30 点下行/上行速率历史（Bytes/s，供双线折线图绘制）
    var rxHistory: [Double] = []
    var txHistory: [Double] = []

    /// 紧凑样式 A 上行文本（如 "0K" / "128K" / "3.4M"）
    var compactTxText: String {
        NetworkSpeedFormatter.compactMenuRate(txBytesPerSec)
    }

    /// 紧凑样式 A 下行文本（如 "0K" / "128K" / "3.4M"）
    var compactRxText: String {
        NetworkSpeedFormatter.compactMenuRate(rxBytesPerSec)
    }

    /// 菜单栏上下行是否同时处于静默（均显示 0K），用于静止桌面防不必要重绘
    var isMenuBarIdle: Bool {
        rxBytesPerSec < NetworkSpeedFormatter.menuBarIdleThresholdBps
            && txBytesPerSec < NetworkSpeedFormatter.menuBarIdleThresholdBps
    }
}

// MARK: - 网速与累计流量格式化工具

enum NetworkSpeedFormatter {
    /// 低于 1 KB/s 在菜单栏紧凑显示中按 0K 处理，避免后台零星心跳频繁触发重绘与 GPU 唤醒
    static let menuBarIdleThresholdBps: Double = 1024.0

    /// 样式 A 紧凑双行菜单栏速率文本（不含箭头，如 "0K"、"2.4K"、"128K"、"3.4M"、"1.2G"）
    static func compactMenuRate(_ bytesPerSec: Double) -> String {
        let bps = max(0.0, bytesPerSec)
        if bps < menuBarIdleThresholdBps {
            return "0K"
        }
        let kb = bps / 1024.0
        if kb < 9.95 {
            return String(format: "%.1fK", kb)
        }
        if kb < 999.5 {
            return String(format: "%.0fK", kb)
        }
        let mb = kb / 1024.0
        if mb < 99.95 {
            return String(format: "%.1fM", mb)
        }
        if mb < 999.5 {
            return String(format: "%.0fM", mb)
        }
        let gb = mb / 1024.0
        return String(format: "%.1fG", gb)
    }

    /// 悬浮窗大号速率拆分为数值与单位（如 ("3.42", "MB/s")、("128", "KB/s")、("0", "B/s")）
    static func splitDetailedRate(_ bytesPerSec: Double) -> (value: String, unit: String) {
        let bps = max(0.0, bytesPerSec)
        if bps < 1024.0 {
            return (String(format: "%.0f", bps), "B/s")
        }
        let kb = bps / 1024.0
        if kb < 99.95 {
            return (String(format: "%.1f", kb), "KB/s")
        }
        if kb < 999.5 {
            return (String(format: "%.0f", kb), "KB/s")
        }
        let mb = kb / 1024.0
        if mb < 99.95 {
            return (String(format: "%.2f", mb), "MB/s")
        }
        if mb < 999.5 {
            return (String(format: "%.1f", mb), "MB/s")
        }
        let gb = mb / 1024.0
        return (String(format: "%.2f", gb), "GB/s")
    }

    /// 完整单行速率文本（用于 ToolTip 与诊断快照，如 "3.42 MB/s"）
    static func detailedRate(_ bytesPerSec: Double) -> String {
        let parts = splitDetailedRate(bytesPerSec)
        return "\(parts.value) \(parts.unit)"
    }

    /// 本次开机累计流量格式化（如 "0 B"、"246 MB"、"1.28 GB"、"1.05 TB"）
    static func totalBytes(_ bytes: UInt64) -> String {
        let b = Double(bytes)
        if b < 1024.0 {
            return "\(bytes) B"
        }
        let kb = b / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        if mb < 1024.0 {
            return String(format: mb < 100.0 ? "%.1f MB" : "%.0f MB", mb)
        }
        let gb = mb / 1024.0
        if gb < 1024.0 {
            return String(format: "%.2f GB", gb)
        }
        let tb = gb / 1024.0
        return String(format: "%.2f TB", tb)
    }
}

// MARK: - 零子进程 BSD 原生实时网速采样器

/// 通过 Darwin 原生 sysctl(NET_RT_IFLIST2) 读取 64-bit 物理网卡字节计数，并内置 32-bit 回绕与唤醒防尖峰保护
final class NetworkSpeedMonitor {
    /// 合法采样时间间隔上下限：支持 1/2/5/10s 低频采样，超出 15s 视作休眠/挂起断点重建基线防假峰值
    static let minValidIntervalSec: TimeInterval = 0.1
    static let maxValidIntervalSec: TimeInterval = 15.0
    static let maxHistoryPoints: Int = 30
    /// 32-bit 回绕保护单秒合理增量上限（1.5 GB/s）；超过则视为驱动重置归零而非真实回绕
    static let maxPlausible32BitWrapDelta: UInt64 = 1_500_000_000

    private struct BaselineEntry {
        let rxBytes: UInt64
        let txBytes: UInt64
        let is32Bit: Bool
    }

    private var lastTimestamp: TimeInterval?
    private var lastCounters: [String: BaselineEntry] = [:]
    private var lastActiveInterface: String = ""
    private var rxHistory: [Double] = []
    private var txHistory: [Double] = []
    private var interfaceKindCache: [String: NetworkLinkKind] = [:]
    private var lastCachedIPv4Interface: String = ""
    private var lastCachedIPv4: String = ""

    /// 休眠前或唤醒后调用：清空旧基线，确保醒来首帧不闪出异常大速率
    func reset() {
        lastTimestamp = nil
        lastCounters.removeAll()
        interfaceKindCache.removeAll()
    }

    /// 判定接口是否为需统计的物理联网接口（保留 en* 与蜂窝 pdp_ip*，过滤 lo0/utun/awdl/llw/bridge 等防重复计数）
    static func isPhysicalInterface(name: String, isLoopback: Bool) -> Bool {
        if isLoopback || name.isEmpty { return false }
        if name.hasPrefix("en") {
            let suffix = name.dropFirst(2)
            return !suffix.isEmpty && suffix.allSatisfy { $0.isNumber }
        }
        if name.hasPrefix("pdp_ip") {
            let suffix = name.dropFirst(6)
            return !suffix.isEmpty && suffix.allSatisfy { $0.isNumber }
        }
        return false
    }

    /// 计算两次计数间的安全增量（处理 32-bit 无符号回绕与计数器归零/重置防尖峰）
    static func safeByteDelta(previous: UInt64, current: UInt64, is32Bit: Bool) -> UInt64 {
        if current >= previous {
            return current - previous
        }
        if is32Bit {
            let prev32 = previous & 0xFFFF_FFFF
            let cur32 = current & 0xFFFF_FFFF
            let wrapped = (UInt64(UInt32.max) + 1 - prev32) + cur32
            return wrapped <= maxPlausible32BitWrapDelta ? wrapped : 0
        }
        // 64-bit 计数倒退代表网卡驱动重载或计数器重置，安全归零避免虚假尖峰
        return 0
    }

    /// 从当前 macOS 系统实时采样一次（优先 NET_RT_IFLIST2 64-bit 计数，失败时自动降级 getifaddrs）
    func sampleSystem(
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        includeAddressDetail: Bool = true
    ) -> NetworkTelemetry {
        let counters = Self.readSystemInterfaces()
        var tel = sample(counters: counters, at: now)
        if tel.isConnected && !tel.activeInterface.isEmpty {
            tel.primaryKind = kindOfInterface(tel.activeInterface)
            if includeAddressDetail {
                let ip = Self.readPrimaryIPv4(preferredInterface: tel.activeInterface)
                lastCachedIPv4Interface = tel.activeInterface
                lastCachedIPv4 = ip
                tel.primaryIPv4 = ip
            } else if lastCachedIPv4Interface == tel.activeInterface {
                tel.primaryIPv4 = lastCachedIPv4
            }
        } else {
            tel.primaryKind = .none
            tel.primaryIPv4 = ""
            lastCachedIPv4Interface = ""
            lastCachedIPv4 = ""
        }
        return tel
    }

    private func appendHistory(rx: Double, tx: Double) {
        rxHistory.append(max(0.0, rx))
        txHistory.append(max(0.0, tx))
        if rxHistory.count > Self.maxHistoryPoints {
            rxHistory.removeFirst(rxHistory.count - Self.maxHistoryPoints)
        }
        if txHistory.count > Self.maxHistoryPoints {
            txHistory.removeFirst(txHistory.count - Self.maxHistoryPoints)
        }
    }

    /// 基于给定接口快照与单调时间戳执行一次差分计算（纯逻辑，便于单元测试精确覆盖）
    func sample(counters: [NetworkInterfaceCounter], at now: TimeInterval) -> NetworkTelemetry {
        let physicalActive = counters.filter {
            $0.isUpAndRunning && Self.isPhysicalInterface(name: $0.name, isLoopback: $0.isLoopback)
        }

        // 若没有任何 UP|RUNNING 的物理网卡，或全部物理网卡均无 IP 且无流量：立即归零并重置基线防重连尖峰
        let hasAnyIP = physicalActive.contains { $0.hasIPAddress }
        if physicalActive.isEmpty || !hasAnyIP {
            reset()
            lastActiveInterface = ""
            appendHistory(rx: 0, tx: 0)
            return NetworkTelemetry(
                rxBytesPerSec: 0,
                txBytesPerSec: 0,
                totalRxBytes: 0,
                totalTxBytes: 0,
                activeInterface: "",
                isConnected: false,
                hasValidDelta: false,
                primaryKind: .none,
                primaryIPv4: "",
                totalRxPackets: 0,
                totalTxPackets: 0,
                totalErrors: 0,
                rxHistory: rxHistory,
                txHistory: txHistory
            )
        }

        // 只汇总具备运行态（优先已分配 IP；若存在多块活跃物理网卡，全量汇总所有带 IP 的物理口）
        let connectedList = physicalActive.filter { $0.hasIPAddress }
        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0
        var totalRxPkts: UInt64 = 0
        var totalTxPkts: UInt64 = 0
        var totalErrs: UInt64 = 0
        var nextCounters: [String: BaselineEntry] = [:]
        nextCounters.reserveCapacity(connectedList.count)

        for iface in connectedList {
            totalRx &+= iface.rxBytes
            totalTx &+= iface.txBytes
            totalRxPkts &+= iface.rxPackets
            totalTxPkts &+= iface.txPackets
            totalErrs &+= iface.errors
            nextCounters[iface.name] = BaselineEntry(
                rxBytes: iface.rxBytes,
                txBytes: iface.txBytes,
                is32Bit: iface.is32BitCounter
            )
        }

        let dt = lastTimestamp.map { now - $0 }
        let isIntervalValid = (dt != nil)
            && (dt! >= Self.minValidIntervalSec)
            && (dt! <= Self.maxValidIntervalSec)

        var sumDeltaRx: UInt64 = 0
        var sumDeltaTx: UInt64 = 0
        var busiestIfaceName: String?
        var busiestDelta: UInt64 = 0

        if isIntervalValid {
            for iface in connectedList {
                // 新上线接口只建基线，不把开机累计值当成 1 秒瞬时网速
                guard let prev = lastCounters[iface.name] else { continue }
                let dRx = Self.safeByteDelta(
                    previous: prev.rxBytes,
                    current: iface.rxBytes,
                    is32Bit: iface.is32BitCounter || prev.is32Bit
                )
                let dTx = Self.safeByteDelta(
                    previous: prev.txBytes,
                    current: iface.txBytes,
                    is32Bit: iface.is32BitCounter || prev.is32Bit
                )
                sumDeltaRx &+= dRx
                sumDeltaTx &+= dTx
                let combined = dRx &+ dTx
                if combined > busiestDelta {
                    busiestDelta = combined
                    busiestIfaceName = iface.name
                }
            }
        }

        // 选择主活跃接口名：优先本秒流量最大 -> 其次沿用上次活跃且仍在线 -> 其次开机累计流量最大 -> 首个接口
        let chosenIface: String
        if let busy = busiestIfaceName {
            chosenIface = busy
        } else if !lastActiveInterface.isEmpty, connectedList.contains(where: { $0.name == lastActiveInterface }) {
            chosenIface = lastActiveInterface
        } else if let maxTotal = connectedList.max(by: { ($0.rxBytes &+ $0.txBytes) < ($1.rxBytes &+ $1.txBytes) }) {
            chosenIface = maxTotal.name
        } else {
            chosenIface = connectedList.first?.name ?? ""
        }

        lastTimestamp = now
        lastCounters = nextCounters
        lastActiveInterface = chosenIface

        let rxSpeed = isIntervalValid ? Double(sumDeltaRx) / dt! : 0.0
        let txSpeed = isIntervalValid ? Double(sumDeltaTx) / dt! : 0.0
        appendHistory(rx: rxSpeed, tx: txSpeed)

        return NetworkTelemetry(
            rxBytesPerSec: rxSpeed,
            txBytesPerSec: txSpeed,
            totalRxBytes: totalRx,
            totalTxBytes: totalTx,
            activeInterface: chosenIface,
            isConnected: true,
            hasValidDelta: isIntervalValid,
            primaryKind: chosenIface.hasPrefix("pdp_ip") ? .cellular : .wifi,
            primaryIPv4: "",
            totalRxPackets: totalRxPkts,
            totalTxPackets: totalTxPkts,
            totalErrors: totalErrs,
            rxHistory: rxHistory,
            txHistory: txHistory
        )
    }

    // MARK: - 网卡接口类型识别与主活跃口 IPv4 提取

    private func kindOfInterface(_ bsdName: String) -> NetworkLinkKind {
        if let cached = interfaceKindCache[bsdName] {
            return cached
        }
        let kind = Self.classifyInterface(bsdName)
        interfaceKindCache[bsdName] = kind
        return kind
    }

    private static func classifyInterface(_ bsdName: String) -> NetworkLinkKind {
        if bsdName.hasPrefix("pdp_ip") {
            return .cellular
        }
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for iface in all {
                guard let name = SCNetworkInterfaceGetBSDName(iface) as String?, name == bsdName else { continue }
                if let type = SCNetworkInterfaceGetInterfaceType(iface) {
                    if CFEqual(type, kSCNetworkInterfaceTypeIEEE80211) {
                        return .wifi
                    }
                    if CFEqual(type, kSCNetworkInterfaceTypeWWAN) {
                        return .cellular
                    }
                }
                break
            }
        }

        // 通过 IORegistry 父级链路检测 USB 网卡（参照 ErhaiStatus IOUSBHostDevice 向上遍历）
        if let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            if service != 0 {
                defer { IOObjectRelease(service) }
                if conformsUpward(service: service, className: "IO80211Interface") ||
                   conformsUpward(service: service, className: "IO80211Controller") {
                    return .wifi
                }
                if conformsUpward(service: service, className: "IOUSBHostDevice") {
                    return .usb
                }
            }
        }
        return .ethernet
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

    /// 提取主活跃物理接口的可路由 IPv4 地址（优先匹配主口并过滤 169.254.x.x 链路本地地址）
    static func readPrimaryIPv4(preferredInterface: String) -> String {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return ""
        }
        defer { freeifaddrs(first) }

        var bestRank = 0
        var bestIP = ""
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cursor {
            let ifa = ptr.pointee
            let flags = Int32(ifa.ifa_flags)
            if (flags & IFF_UP) != 0,
               (flags & IFF_RUNNING) != 0,
               (flags & IFF_LOOPBACK) == 0,
               let addr = ifa.ifa_addr,
               Int32(addr.pointee.sa_family) == AF_INET {
                let name = String(cString: ifa.ifa_name)
                if isPhysicalInterface(name: name, isLoopback: false) {
                    var sin = sockaddr_in()
                    memcpy(&sin, addr, MemoryLayout<sockaddr_in>.size)
                    var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var addrVal = sin.sin_addr
                    if inet_ntop(AF_INET, &addrVal, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: ipBuf)
                        let routable = !ip.hasPrefix("169.254.")
                        let isPreferred = (!preferredInterface.isEmpty && name == preferredInterface)
                        let rank = (isPreferred ? 4 : 0) + (routable ? 2 : 0) + 1
                        if rank > bestRank {
                            bestRank = rank
                            bestIP = ip
                        }
                    }
                }
            }
            cursor = ifa.ifa_next
        }
        return bestIP
    }

    // MARK: - Darwin 底层零子进程读取（sysctl NET_RT_IFLIST2 64-bit + getifaddrs IP 状态辅助）

    static func readSystemInterfaces() -> [NetworkInterfaceCounter] {
        let ipSet = readInterfacesWithIPAddress()
        if let list64 = readViaSysctlIfList2(ipInterfaces: ipSet), !list64.isEmpty {
            return list64
        }
        return readViaGetIfAddrs(ipInterfaces: ipSet)
    }

    /// 轻量扫描当前持有 IPv4 或非纯本地回环 IPv6 地址的接口名集合（单次 getifaddrs，<0.03ms）
    private static func readInterfacesWithIPAddress() -> Set<String> {
        var result = Set<String>()
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return result
        }
        defer { freeifaddrs(first) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cursor {
            let ifa = ptr.pointee
            let flags = Int32(ifa.ifa_flags)
            if (flags & IFF_UP) != 0,
               (flags & IFF_RUNNING) != 0,
               (flags & IFF_LOOPBACK) == 0,
               let addr = ifa.ifa_addr {
                let family = Int32(addr.pointee.sa_family)
                if family == AF_INET {
                    result.insert(String(cString: ifa.ifa_name))
                } else if family == AF_INET6 {
                    var sin6 = sockaddr_in6()
                    memcpy(&sin6, addr, MemoryLayout<sockaddr_in6>.size)
                    // 忽略仅用于未连网接口的 fe80:: link-local 地址，保留全局/ULA IPv6
                    let b0 = sin6.sin6_addr.__u6_addr.__u6_addr8.0
                    let b1 = sin6.sin6_addr.__u6_addr.__u6_addr8.1
                    let isLinkLocal = (b0 == 0xFE) && ((b1 & 0xC0) == 0x80)
                    if !isLinkLocal {
                        result.insert(String(cString: ifa.ifa_name))
                    }
                }
            }
            cursor = ifa.ifa_next
        }
        return result
    }

    /// 使用 sysctl(CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0) 直接获取 64-bit if_data64 字节计数器
    private static func readViaSysctlIfList2(ipInterfaces: Set<String>) -> [NetworkInterfaceCounter]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len: Int = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &len, nil, 0) == 0, len > 0 else {
            return nil
        }

        // 预留 1024 字节余量防止接口表并发变动导致缓冲不足
        var bufLen = len + 1024
        var buffer = [UInt8](repeating: 0, count: bufLen)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &bufLen, nil, 0) == 0, bufLen > 0 else {
            return nil
        }

        var counters: [NetworkInterfaceCounter] = []
        var offset = 0
        let hdrMinSize = MemoryLayout<if_msghdr>.size
        let hdr2Size = MemoryLayout<if_msghdr2>.size

        buffer.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while offset + hdrMinSize <= bufLen {
                var hdr = if_msghdr()
                memcpy(&hdr, base.advanced(by: offset), hdrMinSize)
                let msgLen = Int(hdr.ifm_msglen)
                if msgLen <= 0 || offset + msgLen > bufLen {
                    break
                }

                if Int32(hdr.ifm_type) == RTM_IFINFO2 && offset + hdr2Size <= bufLen {
                    var msg = if_msghdr2()
                    memcpy(&msg, base.advanced(by: offset), hdr2Size)

                    var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(msg.ifm_index), &nameBuf) != nil {
                        let name = String(cString: nameBuf)
                        let flags = msg.ifm_flags
                        let isUpRunning = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                        let isLoop = (flags & IFF_LOOPBACK) != 0
                        counters.append(
                            NetworkInterfaceCounter(
                                name: name,
                                isUpAndRunning: isUpRunning,
                                isLoopback: isLoop,
                                hasIPAddress: ipInterfaces.contains(name),
                                rxBytes: msg.ifm_data.ifi_ibytes,
                                txBytes: msg.ifm_data.ifi_obytes,
                                is32BitCounter: false,
                                rxPackets: msg.ifm_data.ifi_ipackets,
                                txPackets: msg.ifm_data.ifi_opackets,
                                errors: msg.ifm_data.ifi_ierrors &+ msg.ifm_data.ifi_oerrors
                            )
                        )
                    }
                }
                offset += msgLen
            }
        }
        return counters
    }

    /// 兜底回退方案：通过 getifaddrs() 读取 AF_LINK 的 32-bit if_data 计数（自动启用 32-bit 回绕保护）
    private static func readViaGetIfAddrs(ipInterfaces: Set<String>) -> [NetworkInterfaceCounter] {
        var counters: [NetworkInterfaceCounter] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return counters
        }
        defer { freeifaddrs(first) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cursor {
            let ifa = ptr.pointee
            if let addr = ifa.ifa_addr,
               Int32(addr.pointee.sa_family) == AF_LINK,
               let dataPtr = ifa.ifa_data {
                let name = String(cString: ifa.ifa_name)
                let flags = Int32(ifa.ifa_flags)
                var data = if_data()
                memcpy(&data, dataPtr, MemoryLayout<if_data>.size)
                counters.append(
                    NetworkInterfaceCounter(
                        name: name,
                        isUpAndRunning: (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0,
                        isLoopback: (flags & IFF_LOOPBACK) != 0,
                        hasIPAddress: ipInterfaces.contains(name),
                        rxBytes: UInt64(data.ifi_ibytes),
                        txBytes: UInt64(data.ifi_obytes),
                        is32BitCounter: true,
                        rxPackets: UInt64(data.ifi_ipackets),
                        txPackets: UInt64(data.ifi_opackets),
                        errors: UInt64(data.ifi_ierrors) &+ UInt64(data.ifi_oerrors)
                    )
                )
            }
            cursor = ifa.ifa_next
        }
        return counters
    }
}
