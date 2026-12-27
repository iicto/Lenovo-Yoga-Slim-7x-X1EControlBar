import CoreGraphics
import Darwin
import Foundation
import IOKit

// MARK: - 系统全量遥测数据结构（融合 ErhaiStatus 零子进程原生采集算法）

/// 内存压力等级（对应内核 kern.memorystatus_vm_pressure_level）
enum MemoryPressureLevel: Int, Equatable, Codable {
    case unknown = 0
    case normal = 1
    case warning = 2
    case critical = 4

    var label: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "偏高"
        case .critical: return "紧张"
        case .unknown: return "未知"
        }
    }
}

/// 按需采样位掩码：面板收起时可跳过高开销或不可见项，降低待机唤醒能耗
struct SystemDetailSampleMask: OptionSet {
    let rawValue: UInt32

    static let cpu = SystemDetailSampleMask(rawValue: 1 << 0)
    static let memory = SystemDetailSampleMask(rawValue: 1 << 1)
    static let loadAvg = SystemDetailSampleMask(rawValue: 1 << 2)
    static let swapAndPressure = SystemDetailSampleMask(rawValue: 1 << 3)
    static let storage = SystemDetailSampleMask(rawValue: 1 << 4)
    static let display = SystemDetailSampleMask(rawValue: 1 << 5)

    static let menuBarCore: SystemDetailSampleMask = [.cpu, .memory]
    static let all: SystemDetailSampleMask = [.cpu, .memory, .loadAvg, .swapAndPressure, .storage, .display]
}

/// CPU 系统级使用率（用户/系统拆分）与 1/5/15 分钟平均负载
struct CpuSystemMetrics: Equatable {
    var valid: Bool = false
    var userPercent: Double = 0
    var systemPercent: Double = 0
    var totalPercent: Double = 0
    var loadAvg1: Double = 0
    var loadAvg5: Double = 0
    var loadAvg15: Double = 0
    var loadValid: Bool = false
    /// 最近 30 点总占用率环形缓冲（0...100，供迷你折线图绘制）
    var history: [Double] = []
}

/// 内存细分占用、压力等级与交换空间遥测
struct MemorySystemMetrics: Equatable {
    var valid: Bool = false
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var appBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var usedPercent: Double = 0
    var swapUsedBytes: UInt64 = 0
    var swapTotalBytes: UInt64 = 0
    var swapValid: Bool = false
    var pressure: MemoryPressureLevel = .normal
}

/// 系统主数据卷存储空间遥测
struct StorageSystemMetrics: Equatable {
    var valid: Bool = false
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var freeBytes: UInt64 = 0

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100.0, max(0.0, Double(usedBytes) * 100.0 / Double(totalBytes)))
    }
}

/// 主显示器分辨率、刷新率与 Yoga OLED 面板亮度遥测
struct DisplaySystemMetrics: Equatable {
    var valid: Bool = false
    var widthPx: Int = 0
    var heightPx: Int = 0
    var refreshHz: Double = 0
    var oledBrightnessPct: Int? = nil

    var summaryText: String {
        guard valid, widthPx > 0, heightPx > 0 else { return "--" }
        var parts = ["\(widthPx)×\(heightPx)"]
        if refreshHz >= 1.0 {
            parts.append(String(format: "%.0f Hz", refreshHz))
        }
        if let pct = oledBrightnessPct {
            parts.append("OLED \(pct)%")
        }
        return parts.joined(separator: " · ")
    }
}

/// 系统总览聚合快照
struct SystemOverviewSnapshot: Equatable {
    var cpu = CpuSystemMetrics()
    var memory = MemorySystemMetrics()
    var storage = StorageSystemMetrics()
    var display = DisplaySystemMetrics()
    var uptimeSeconds: TimeInterval = 0
    var kernelRelease: String = ""
    var osVersionSummary: String = ""
    var machineName: String = ""
    var gpuModelName: String = ""
    var thermalStateRaw: Int = 0
}

// MARK: - 系统指标格式化工具（纯函数，支持单元测试精确验证）

enum SystemMetricsFormatter {
    /// 格式化存储与内存字节数（如 "0 B"、"512 MB"、"10.2 GB"、"994 GB"）
    static func formatBytes(_ bytes: UInt64, decimalUnit: Bool = false) -> String {
        if bytes == 0 { return "0 B" }
        let base: Double = decimalUnit ? 1000.0 : 1024.0
        let val = Double(bytes)
        if val < base {
            return "\(bytes) B"
        }
        let kb = val / base
        if kb < base {
            return String(format: kb < 10 ? "%.1f KB" : "%.0f KB", kb)
        }
        let mb = kb / base
        if mb < base {
            return String(format: mb < 100 ? "%.1f MB" : "%.0f MB", mb)
        }
        let gb = mb / base
        if gb < base {
            return String(format: gb < 100 ? "%.1f GB" : "%.0f GB", gb)
        }
        let tb = gb / base
        return String(format: "%.2f TB", tb)
    }

    /// 格式化系统运行时长（如 "5 小时 47 分"、"2 天 4 小时"、"18 分钟"）
    static func formatUptime(_ seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int(seconds / 60.0))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let mins = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天 \(mins) 分"
        }
        if hours > 0 {
            return "\(hours) 小时 \(mins) 分"
        }
        return "\(max(1, mins)) 分钟"
    }

    /// 格式化电池预计充/放电时长（分钟）
    static func formatEtaMinutes(_ minutes: Int) -> String? {
        guard minutes > 0, minutes < 65535 else { return nil }
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 {
            return mins > 0 ? "\(hours) 小时 \(mins) 分" : "\(hours) 小时"
        }
        return "\(mins) 分钟"
    }

    /// 格式化报文大数（千分位分组，如 "1,284,310"）
    static func formatPacketCount(_ count: UInt64) -> String {
        if count < 1000 { return "\(count)" }
        let digits = String(count)
        var out = ""
        out.reserveCapacity(digits.count + digits.count / 3)
        let total = digits.count
        for (idx, ch) in digits.enumerated() {
            if idx > 0 && (total - idx) % 3 == 0 {
                out.append(",")
            }
            out.append(ch)
        }
        return out
    }

    /// 将进程热压原始值转为中文状态标签
    static func thermalStateLabel(_ raw: Int) -> String {
        switch raw {
        case 0: return "正常"
        case 1: return "温和"
        case 2: return "偏热"
        case 3: return "过热降频"
        default: return "正常"
        }
    }
}

// MARK: - 零子进程 Mach / BSD / IOKit 原生系统指标采集器

final class SystemMetricsCollector {
    static let maxHistoryPoints = 30

    private let host: host_t
    private var pageSize: vm_size_t = 4096
    private var totalMemoryBytes: UInt64 = 0
    private var bootEpochSec: TimeInterval = 0
    private var cachedKernelRelease: String = ""
    private var cachedOsVersion: String = ""
    private var cachedMachineName: String = ""
    private var cachedGpuModelName: String = ""

    // 上一帧 Mach CPU Tick 基线
    private var hasPrevCpuTicks: Bool = false
    private var prevUserTicks: UInt64 = 0
    private var prevNiceTicks: UInt64 = 0
    private var prevSysTicks: UInt64 = 0
    private var prevIdleTicks: UInt64 = 0
    private var lastCpuMetrics = CpuSystemMetrics()
    private var cpuHistory: [Double] = []

    // 低频项缓存（避免每次刷新都查 statfs / DisplayMode）
    private var lastStorageSample = StorageSystemMetrics()
    private var lastStorageSampleAt: TimeInterval = -1000
    private var lastDisplaySample = DisplaySystemMetrics()
    private var lastDisplaySampleAt: TimeInterval = -1000
    private var lastSnapshot = SystemOverviewSnapshot()

    init() {
        self.host = mach_host_self()
        var ps: vm_size_t = 4096
        if host_page_size(host, &ps) == KERN_SUCCESS, ps > 0 {
            self.pageSize = ps
        }
        self.totalMemoryBytes = Self.readSysctlU64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory

        var bt = timeval()
        var btSize = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &bt, &btSize, nil, 0) == 0 {
            self.bootEpochSec = TimeInterval(bt.tv_sec) + TimeInterval(bt.tv_usec) / 1_000_000.0
        }

        self.cachedKernelRelease = Self.readSysctlString("kern.osrelease") ?? ""
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let build = Self.readSysctlString("kern.osversion") ?? ""
        self.cachedOsVersion = build.isEmpty
            ? "macOS \(v.majorVersion).\(v.minorVersion)"
            : "macOS \(v.majorVersion).\(v.minorVersion) (\(build))"
        self.cachedMachineName = Self.readMachineName()
        self.cachedGpuModelName = Self.readGpuModelName()
    }

    deinit {
        if host != 0 {
            mach_port_deallocate(mach_task_self_, host)
        }
    }

    /// 休眠唤醒或屏幕重开时重置 CPU 差分基线，避免跨休眠瞬时百分比异常
    func reset() {
        hasPrevCpuTicks = false
        lastDisplaySampleAt = -1000
    }

    /// 屏幕配置变化时失效显示缓存
    func invalidateDisplayCache() {
        lastDisplaySampleAt = -1000
    }

    /// 采集系统全量遥测（按掩码按需采样）
    func sample(mask: SystemDetailSampleMask, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> SystemOverviewSnapshot {
        var out = lastSnapshot
        out.kernelRelease = cachedKernelRelease
        out.osVersionSummary = cachedOsVersion
        out.machineName = cachedMachineName
        out.gpuModelName = cachedGpuModelName
        out.thermalStateRaw = ProcessInfo.processInfo.thermalState.rawValue

        if bootEpochSec > 0 {
            out.uptimeSeconds = max(0, Date().timeIntervalSince1970 - bootEpochSec)
        } else {
            out.uptimeSeconds = now
        }

        if mask.contains(.cpu) {
            var cpu = sampleCpuUsage()
            if mask.contains(.loadAvg) {
                var loads: [Double] = [0, 0, 0]
                if getloadavg(&loads, 3) == 3 {
                    cpu.loadAvg1 = loads[0]
                    cpu.loadAvg5 = loads[1]
                    cpu.loadAvg15 = loads[2]
                    cpu.loadValid = true
                }
            }
            out.cpu = cpu
        } else if mask.contains(.loadAvg) {
            var loads: [Double] = [0, 0, 0]
            if getloadavg(&loads, 3) == 3 {
                out.cpu.loadAvg1 = loads[0]
                out.cpu.loadAvg5 = loads[1]
                out.cpu.loadAvg15 = loads[2]
                out.cpu.loadValid = true
            }
        }

        if mask.contains(.memory) {
            var mem = sampleMemoryUsage()
            if mask.contains(.swapAndPressure) {
                applySwapAndPressure(into: &mem)
            } else {
                mem.swapUsedBytes = lastSnapshot.memory.swapUsedBytes
                mem.swapTotalBytes = lastSnapshot.memory.swapTotalBytes
                mem.swapValid = lastSnapshot.memory.swapValid
                mem.pressure = lastSnapshot.memory.pressure
            }
            out.memory = mem
        } else if mask.contains(.swapAndPressure) {
            var mem = out.memory
            applySwapAndPressure(into: &mem)
            out.memory = mem
        }

        if mask.contains(.storage) {
            if !lastStorageSample.valid || (now - lastStorageSampleAt) >= 30.0 {
                lastStorageSample = sampleStorage()
                lastStorageSampleAt = now
            }
            out.storage = lastStorageSample
        }

        if mask.contains(.display) {
            if !lastDisplaySample.valid || (now - lastDisplaySampleAt) >= 4.0 {
                lastDisplaySample = sampleDisplay()
                lastDisplaySampleAt = now
            }
            out.display = lastDisplaySample
        }

        lastSnapshot = out
        return out
    }

    /// 演示模式仿真数据（供 --demo 与离线截图自测稳定展示）
    func sampleDemo(tick: Int, avgBusyPct: Double) -> SystemOverviewSnapshot {
        let totalPct = min(98.0, max(4.0, avgBusyPct))
        let sysPct = min(totalPct * 0.35, max(2.2, totalPct * 0.32))
        let userPct = max(1.0, totalPct - sysPct)

        if cpuHistory.isEmpty {
            // 预埋 24 点平滑曲线便于首屏立即呈现
            let seed: [Double] = [14, 15, 16, 15, 18, 22, 24, 21, 19, 17, 16, 18, 20, 23, 21, 18, 17, 16, 18, 19, 17, 16, 18, 18]
            cpuHistory = seed
        }
        appendCpuHistory(totalPct)

        let gb: UInt64 = 1024 * 1024 * 1024
        let appB = UInt64(10.2 * Double(gb))
        let wiredB = UInt64(3.8 * Double(gb))
        let compB = UInt64((2.5 + sin(Double(tick) * 0.15) * 0.15) * Double(gb))
        let usedB = appB + wiredB + compB
        let totalB = 32 * gb

        let cpu = CpuSystemMetrics(
            valid: true,
            userPercent: userPct,
            systemPercent: sysPct,
            totalPercent: totalPct,
            loadAvg1: 1.42,
            loadAvg5: 1.28,
            loadAvg15: 1.15,
            loadValid: true,
            history: cpuHistory
        )

        let mem = MemorySystemMetrics(
            valid: true,
            totalBytes: totalB,
            usedBytes: usedB,
            appBytes: appB,
            wiredBytes: wiredB,
            compressedBytes: compB,
            usedPercent: min(100.0, Double(usedB) * 100.0 / Double(totalB)),
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            swapValid: true,
            pressure: .normal
        )

        let storage = StorageSystemMetrics(
            valid: true,
            totalBytes: 994_000_000_000,
            usedBytes: 218_000_000_000,
            freeBytes: 776_000_000_000
        )

        let display = DisplaySystemMetrics(
            valid: true,
            widthPx: 2944,
            heightPx: 1840,
            refreshHz: 90.0,
            oledBrightnessPct: 62
        )

        let out = SystemOverviewSnapshot(
            cpu: cpu,
            memory: mem,
            storage: storage,
            display: display,
            uptimeSeconds: 5 * 3600 + 47 * 60 + TimeInterval(tick),
            kernelRelease: "27.3.0",
            osVersionSummary: "macOS 27.3 (26C60)",
            machineName: "Lenovo Yoga Slim 7x (14Q8X9)",
            gpuModelName: "Adreno X1-85",
            thermalStateRaw: 0
        )
        lastSnapshot = out
        return out
    }

    // MARK: - 内部底层采样实现

    /// 纯数学工具：根据 Mach ticks 差分计算用户/系统/总占比（暴露 internal 供单元测试）
    static func computeCpuPercentages(
        dUser: UInt64,
        dNice: UInt64,
        dSys: UInt64,
        dIdle: UInt64
    ) -> (user: Double, system: Double, total: Double)? {
        let userSum = dUser &+ dNice
        let total = userSum &+ dSys &+ dIdle
        guard total > 0 else { return nil }
        let u = min(100.0, max(0.0, 100.0 * Double(userSum) / Double(total)))
        let s = min(100.0, max(0.0, 100.0 * Double(dSys) / Double(total)))
        let t = min(100.0, max(0.0, 100.0 * Double(userSum &+ dSys) / Double(total)))
        return (u, s, t)
    }

    /// 纯数学工具：由 vm_statistics64 页计数推导内存占用结构（与活动监视器口径一致，暴露 internal 供单测）
    static func computeMemoryMetrics(
        internalPages: UInt64,
        purgeablePages: UInt64,
        wiredPages: UInt64,
        compressorPages: UInt64,
        pageSize: UInt64,
        totalBytes: UInt64
    ) -> MemorySystemMetrics {
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let appB = appPages &* pageSize
        let wiredB = wiredPages &* pageSize
        let compB = compressorPages &* pageSize
        let usedB = appB &+ wiredB &+ compB
        let pct = totalBytes > 0 ? min(100.0, max(0.0, 100.0 * Double(usedB) / Double(totalBytes))) : 0
        return MemorySystemMetrics(
            valid: true,
            totalBytes: totalBytes,
            usedBytes: usedB,
            appBytes: appB,
            wiredBytes: wiredB,
            compressedBytes: compB,
            usedPercent: pct,
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            swapValid: false,
            pressure: .normal
        )
    }

    private func appendCpuHistory(_ value: Double) {
        cpuHistory.append(min(100.0, max(0.0, value)))
        if cpuHistory.count > Self.maxHistoryPoints {
            cpuHistory.removeFirst(cpuHistory.count - Self.maxHistoryPoints)
        }
    }

    private func sampleCpuUsage() -> CpuSystemMetrics {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &numCpuInfo)
        guard kr == KERN_SUCCESS, let info = cpuInfo, cpuCount > 0 else {
            return lastCpuMetrics
        }
        defer {
            let byteSize = vm_size_t(numCpuInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteSize)
        }

        var user: UInt64 = 0
        var nice: UInt64 = 0
        var sys: UInt64 = 0
        var idle: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for i in 0..<Int(cpuCount) {
            let base = i * stride
            user &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            nice &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            sys  &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            idle &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
        }

        var result = lastCpuMetrics
        if hasPrevCpuTicks {
            let dUser = user >= prevUserTicks ? (user - prevUserTicks) : 0
            let dNice = nice >= prevNiceTicks ? (nice - prevNiceTicks) : 0
            let dSys  = sys  >= prevSysTicks  ? (sys  - prevSysTicks)  : 0
            let dIdle = idle >= prevIdleTicks ? (idle - prevIdleTicks) : 0
            if let pct = Self.computeCpuPercentages(dUser: dUser, dNice: dNice, dSys: dSys, dIdle: dIdle) {
                appendCpuHistory(pct.total)
                result.valid = true
                result.userPercent = pct.user
                result.systemPercent = pct.system
                result.totalPercent = pct.total
                result.history = cpuHistory
                lastCpuMetrics = result
            }
        }

        prevUserTicks = user
        prevNiceTicks = nice
        prevSysTicks = sys
        prevIdleTicks = idle
        hasPrevCpuTicks = true
        return result
    }

    private func sampleMemoryUsage() -> MemorySystemMetrics {
        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(host, HOST_VM_INFO64, rebound, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return lastSnapshot.memory
        }
        return Self.computeMemoryMetrics(
            internalPages: UInt64(vmStats.internal_page_count),
            purgeablePages: UInt64(vmStats.purgeable_count),
            wiredPages: UInt64(vmStats.wire_count),
            compressorPages: UInt64(vmStats.compressor_page_count),
            pageSize: UInt64(pageSize),
            totalBytes: totalMemoryBytes
        )
    }

    private func applySwapAndPressure(into mem: inout MemorySystemMetrics) {
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            mem.swapUsedBytes = swap.xsu_used
            mem.swapTotalBytes = swap.xsu_total
            mem.swapValid = true
        }
        if let rawPressure = Self.readSysctlInt32("kern.memorystatus_vm_pressure_level") {
            mem.pressure = MemoryPressureLevel(rawValue: Int(rawPressure)) ?? .normal
        }
    }

    private func sampleStorage() -> StorageSystemMetrics {
        var fs = statfs()
        let ok = statfs("/System/Volumes/Data", &fs) == 0 || statfs("/", &fs) == 0
        guard ok, fs.f_blocks > 0 else {
            return StorageSystemMetrics()
        }
        let blockSize = UInt64(fs.f_bsize)
        let total = UInt64(fs.f_blocks) &* blockSize
        let free = UInt64(fs.f_bavail) &* blockSize
        let used = total > free ? (total - free) : 0
        return StorageSystemMetrics(valid: true, totalBytes: total, usedBytes: used, freeBytes: free)
    }

    private func sampleDisplay() -> DisplaySystemMetrics {
        var out = DisplaySystemMetrics()
        if let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) {
            out.widthPx = mode.pixelWidth
            out.heightPx = mode.pixelHeight
            out.refreshHz = mode.refreshRate
            out.valid = (out.widthPx > 0 && out.heightPx > 0)
        }

        // 优先从 Yoga AppleParavirtDisplay 读取高精度面板刷新率（mHz）与 OLED 亮度百分比
        if let matching = IOServiceMatching("AppleParavirtDisplay") {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            if service != 0 {
                defer { IOObjectRelease(service) }
                if let hzNum = IORegistryEntryCreateCFProperty(service, "X1EDpuPanelMilliHz" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber {
                    let hz = hzNum.doubleValue / 1000.0
                    if hz >= 10.0 {
                        out.refreshHz = hz
                    }
                }
                if let oledStr = IORegistryEntryCreateCFProperty(service, "X1EOledBrightness" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                    for token in oledStr.split(separator: " ") where token.hasPrefix("pct=") {
                        if let pct = Int(token.dropFirst(4)) {
                            out.oledBrightnessPct = min(100, max(0, pct))
                        }
                    }
                }
            }
        }
        return out
    }

    private static func readSysctlU64(_ name: String) -> UInt64? {
        var val: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        return sysctlbyname(name, &val, &size, nil, 0) == 0 ? val : nil
    }

    private static func readSysctlInt32(_ name: String) -> Int32? {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &val, &size, nil, 0) == 0 ? val : nil
    }

    private static func readSysctlString(_ name: String) -> String? {
        var size = 256
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0, size > 0 else { return nil }
        return String(cString: buf)
    }

    private static func readMachineName() -> String {
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        if product != 0 {
            defer { IOObjectRelease(product) }
            if let prop = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                if let data = prop as? Data, let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0 \n\r")), !text.isEmpty {
                    return text
                }
                if let text = prop as? String, !text.isEmpty {
                    return text
                }
            }
        }
        return readSysctlString("hw.model") ?? "Mac"
    }

    private static func readGpuModelName() -> String {
        guard let matching = IOServiceMatching("IOAccelerator") else { return "Adreno X1-85" }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return "Adreno X1-85" }
        defer { IOObjectRelease(service) }
        if let model = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String, !model.isEmpty {
            return model
        }
        return "Adreno X1-85"
    }
}
