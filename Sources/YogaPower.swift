import Foundation

// MARK: - Yoga Slim 7x PLD 硬件分路功率采样（debug.x1e_power）

/// 解析 debug.x1e_power 单窗口有效硬件分路功耗帧（单位 mW）
struct PLDSample: Equatable {
    let stamp: UInt64
    let window: String
    let clusters: [Int]
    let gpuRaw: Int
    let usbIn: Int
    let usbOut: Int
    let system: Int

    init?(_ payload: Substring, window: String) {
        let fields = payload.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 8, let stamp = UInt64(fields[0]), stamp > 0 else { return nil }
        let values = fields.dropFirst().compactMap { Int32($0).map(Int.init) }
        guard values.count == 7, values[6] > 0 else { return nil }
        self.stamp = stamp
        self.window = window
        self.clusters = Array(values.prefix(3))
        self.gpuRaw = values[3]
        self.usbIn = values[4]
        self.usbOut = values[5]
        self.system = values[6]
    }

    /// 供演示模式与单元测试构造
    init(
        stamp: UInt64,
        window: String,
        clusters: [Int],
        gpuRaw: Int,
        usbIn: Int,
        usbOut: Int,
        system: Int
    ) {
        self.stamp = stamp
        self.window = window
        self.clusters = clusters
        self.gpuRaw = gpuRaw
        self.usbIn = usbIn
        self.usbOut = usbOut
        self.system = system
    }

    var systemW: Double { Double(system) / 1000.0 }

    var clusterW: [Double]? {
        clusters.count == 3 && clusters.allSatisfy { $0 >= 0 }
            ? clusters.map { Double($0) / 1000.0 }
            : nil
    }

    var cpuTotalW: Double? {
        clusterW.map { $0.reduce(0, +) }
    }
}

/// 严格按窗口追踪时间戳递增的 PLD 读取器（DSP 重置后的首帧仅作基准，防重复帧与回绕脏帧）
struct PLDReader {
    private var stamps: [String: UInt64] = [:]

    mutating func next(_ line: String) -> PLDSample? {
        var fresh = [String: PLDSample]()
        for token in line.split(separator: " ") {
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0] == "ms1000" || pair[0] == "ms100" else { continue }
            let key = String(pair[0])
            guard let sample = PLDSample(pair[1], window: key) else { continue }
            // 两个窗口分别确认时戳前进，DSP 重置后的第一帧仅记录基准不输出
            if let last = stamps[key], sample.stamp > last {
                fresh[key] = sample
            }
            stamps[key] = sample.stamp
        }
        return fresh["ms1000"] ?? fresh["ms100"]
    }
}

// MARK: - PSCI 空闲态诊断（machdep.x1e_idle）

struct IdleStatus: Equatable {
    var state = "—"
    var ok = "—"
    var errors = "—"
    var status = "不可用"

    var isAvailable: Bool {
        state != "—"
    }

    init(_ line: String = "") {
        var values: [Substring: Substring] = [:]
        for token in line.split(separator: " ") {
            let pair = token.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                values[pair[0]] = pair[1]
            }
        }
        guard let raw = values["state"], raw.hasPrefix("0x"),
              let value = UInt32(raw.dropFirst(2), radix: 16) else { return }
        state = "0x" + String(value, radix: 16)
        ok = values["ok"].flatMap { UInt64($0) }.map(String.init) ?? "—"
        errors = values["err"].flatMap { UInt64($0) }.map(String.init) ?? "—"
        if values["fallback"] == "1" {
            status = "已回退"
        } else if values["enabled"] == "1" {
            status = "已启用"
        } else if values["enabled"] == "0" {
            status = "已停用"
        }
    }
}

// MARK: - 统一调控策略（整合原生动态节能 + 静音自适应 + 仅监控 + 手动预设）

enum ControlStrategy: String, CaseIterable, Identifiable {
    case nativeSmart = "nativeSmart"
    case autoQuiet = "autoQuiet"
    case monitorOnly = "monitorOnly"
    case manual = "manual"

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .nativeSmart: return "原生节能"
        case .autoQuiet: return "静音自适应"
        case .monitorOnly: return "仅监控"
        case .manual: return "手动"
        }
    }

    var csvLabel: String {
        switch self {
        case .nativeSmart: return "智能"
        case .autoQuiet: return "自适应"
        case .monitorOnly: return "仅监控"
        case .manual: return "手动"
        }
    }

    var description: String {
        switch self {
        case .nativeSmart:
            return "保留内核动态调频 (gov=3 · 最低 710.4 MHz)，离电自动降低 GPU 加速下限"
        case .autoQuiet:
            return "S0 1.67G ⇄ S1 2.52G ⇄ S2 3.42G 三挡自适应 + 唤醒校频 + EC 协同"
        case .monitorOnly:
            return "只读采集遥测，不主动写入 CPU/GPU 调频参数"
        case .manual:
            return "按所选预设与自定义调频参数持续生效"
        }
    }

    /// 兼容旧版本存储的键名（v1.4.0 及 Kanepan 键名迁移）
    static func fromStored(_ raw: String?) -> ControlStrategy? {
        guard let raw = raw else { return nil }
        if let direct = ControlStrategy(rawValue: raw) {
            return direct
        }
        switch raw {
        case "智能": return .nativeSmart
        case "仅监控": return .monitorOnly
        case "手动": return .manual
        default: return nil
        }
    }
}

// MARK: - 离电自动 GPU 节能（事务级写入与无损回滚）

/// 保留内核的动态调频与热保护，仅在离电时临时降低 GPU 加速下限，插电/退出/休眠时精准还原
struct BatteryGPU {
    private static let limits: [(String, Int32)] = [
        ("debug.x1e_gpu_anim_opp", 0),
        ("debug.x1e_gpu_dcvs_swap_opp", 3),
        ("debug.x1e_gpu_dcvs_target", 75)
    ]

    private var originals: [(key: String, old: Int32, applied: Int32)] = []
    private var active = false
    private var failed = false

    var needsRestore: Bool { !originals.isEmpty }
    var isActive: Bool { active }

    mutating func update(
        onBattery: Bool,
        read: (String) -> Int32?,
        write: (String, Int32) -> Bool
    ) -> String {
        if !onBattery {
            active = false
            failed = false
            return restore(read: read, write: write)
                ? "插电保留系统策略（gov=3）"
                : "GPU 参数恢复失败，请切到仅监控复核"
        }
        if failed || (!active && needsRestore) {
            return "GPU 策略异常，请切到仅监控检查恢复"
        }
        if active {
            return "离电 GPU 节能已生效"
        }
        guard read("debug.x1e_cpufreq_gov") == 3, read("debug.x1e_gpu_opp_lock") == 0 else {
            return "需要内核动态调频 gov=3 且未锁定 GPU"
        }
        let values = Self.limits.compactMap { read($0.0) }
        guard values.count == Self.limits.count else {
            return "缺少 GPU 调频接口，保持只读"
        }
        for ((key, limit), old) in zip(Self.limits, values) {
            let target = key.hasSuffix("_target") ? max(old, limit) : min(old, limit)
            if old == target { continue }
            guard write(key, target) else {
                failed = true
                break
            }
            originals.append((key, old, target))
            if read(key) != target {
                failed = true
                break
            }
        }
        if failed {
            return restore(read: read, write: write)
                ? "GPU 节能写入失败，已无损回退"
                : "部分恢复失败，请检查 GPU 参数"
        }
        active = true
        return "离电 GPU 节能已生效"
    }

    private mutating func restore(
        read: (String) -> Int32?,
        write: (String, Int32) -> Bool
    ) -> Bool {
        originals.removeAll { item in
            guard let current = read(item.key) else { return false }
            // 若已被外部工具修改，则不再覆盖，将其归还外部管理
            if current != item.applied { return true }
            return write(item.key, item.old) && read(item.key) == item.old
        }
        return originals.isEmpty
    }
}

// MARK: - 30 列结构化 CSV 功耗录制（严格零伪造，兼容对比分析脚本）

struct PowerCapture {
    static let csvHeader = "time_unix,mode,ac,window,stamp,sys_mw,c0_mw,c1_mw,c2_mw,gpu_unverified_mw,usb_in_mw,usb_out_mw,cpu_source,cpu_w,battery_signed_w,c0_mhz,c1_mhz,c2_mhz,gpu_mhz,tsens_max_c,gpu_c,psci,ok,err,ddr_llcc_requests,vpu_enc,vpu_dec,cstat_enabled,panel_millihz,brightness_pct"

    let duration: Int
    private(set) var rows = [PowerCapture.csvHeader]
    private var sum = 0
    private var count = 0

    var recordedCount: Int { max(0, rows.count - 1) }
    var remaining: Int { max(0, duration - recordedCount) }

    var summary: String {
        guard count > 0 else { return "已保存 \(recordedCount) 行（无有效 PLD 样本）" }
        return String(format: "SYS 均值 %.2f W · %d 个有效 PLD 点", Double(sum) / Double(count) / 1000.0, count)
    }

    init(minutes: Int) {
        self.duration = max(1, minutes) * 60
    }

    /// 严格仅使用本秒真实新到达的 `power.pld`（不写入 UI 防锯齿保持帧，确保 CSV 科学严谨）
    mutating func append(
        strategy: ControlStrategy,
        battery b: BatteryTelemetry,
        thermal t: ThermalTelemetry,
        power p: CpuPowerSnapshot
    ) {
        let pl = p.pld
        var fields = [
            String(Date().timeIntervalSince1970),
            strategy.csvLabel,
            b.powerSourceKnown ? (b.externalConnected ? "1" : "0") : ""
        ]
        if let pl = pl {
            fields += [pl.window, String(pl.stamp), String(pl.system)]
            fields += (pl.clusters + [pl.gpuRaw, pl.usbIn, pl.usbOut]).map { $0 < 0 ? "" : String($0) }
            sum += pl.system
            count += 1
        } else {
            fields += Array(repeating: "", count: 9)
        }
        fields += [
            p.source.rawValue,
            String(format: "%.3f", p.totalWatts),
            b.voltageMv > 0 ? String(format: "%.3f", b.powerWatts) : ""
        ]
        fields += [t.c0Mhz, t.c1Mhz, t.c2Mhz, t.gpuCurMhz].map { $0 > 0 ? String($0) : "" }
        fields += [
            t.tsensValid ? String(t.maxTempC) : "",
            t.tsensValid ? String(t.gpuTempC) : "",
            t.idle.state,
            t.idle.ok,
            t.idle.errors,
            t.memoryRequests.replacingOccurrences(of: ",", with: "/")
        ]
        let paddedCounters = t.counters.count == 5 ? t.counters : Array(repeating: "", count: 5)
        fields += paddedCounters
        rows.append(fields.joined(separator: ","))
    }
}
