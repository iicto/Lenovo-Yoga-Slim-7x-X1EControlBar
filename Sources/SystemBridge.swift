import CoreAudio
import Foundation
import IOKit

/// 负责与底层 IOKit、sysctl 及 /usr/local/bin/x1e-battery-set 通信的系统桥接层
/// 同时内置可选的演示模式模拟器（仅通过 --demo 或 X1E_DEMO_MODE=1 启用，用于非 Yoga 机型的界面预览验收）
final class SystemBridge {
    static let shared = SystemBridge()
    static let batterySetToolPath = "/usr/local/bin/x1e-battery-set"

    /// 是否处于 UI 演示模式（真机正常启动恒为 false）
    let isDemoMode: Bool

    // PLD 硬件分路功率读取器、离电 GPU 节能事务状态机与实时网速采样器
    private var pldReader = PLDReader()
    private var batteryGPU = BatteryGPU()
    private let networkMonitor = NetworkSpeedMonitor()

    var gpuNeedsRestore: Bool { batteryGPU.needsRestore }

    // 演示模式虚拟状态（仅在 isDemoMode == true 时使用）
    private var demoNetRxTotal: UInt64 = 1_374_389_535
    private var demoNetTxTotal: UInt64 = 258_048_000
    private var demoNetRxHistory: [Double] = [
        420_000, 680_000, 1_120_000, 950_000, 1_850_000, 2_450_000, 3_200_000, 2_760_000,
        1_980_000, 2_310_000, 2_890_000, 3_620_000, 4_120_000, 3_480_000, 2_950_000, 2_610_000,
        2_180_000, 2_440_000, 3_050_000, 2_790_000, 2_480_000, 2_360_000, 2_520_000, 2_410_000
    ]
    private var demoNetTxHistory: [Double] = [
        48_000, 72_000, 96_000, 84_000, 128_000, 165_000, 210_000, 190_000,
        142_000, 158_000, 185_000, 240_000, 265_000, 215_000, 188_000, 176_000,
        152_000, 168_000, 194_000, 186_000, 182_000, 179_000, 192_000, 189_000
    ]
    private var demoMicUseNoiseReduced: Bool = true
    private var demoTick: Int = 0
    private var demoPldStamp: UInt64 = 41_450_000_000
    private var demoBatteryLimitStop: Int = 85
    private var demoBatteryLimitResume: Int = 80
    private var demoEcMode: EcFanMode = .quiet
    private var demoEcTempC: Double = 47.0
    private var demoSocTempC: Double = 51.0
    private var demoFanRpm: Int = 0
    private var demoCpuGov: Int = 3
    private var demoCpuKhz: Int = 1670400
    private var demoInputBoost: Int = 0
    private var demoDdrFloor: Int = 0
    private var demoThermalLimitC: Int = 80
    private var demoGpuSlumber: Int = 1
    private var demoGpuAnimOpp: Int = 0
    private var demoGpuComputeBoost: Int = 0
    private var demoGpuDcvsSwapOpp: Int = 3
    private var demoGpuDcvsTarget: Int = 75
    private var demoGpuOppLock: Int = 0
    private var demoExternalConnected: Bool = false

    private init() {
        let args = ProcessInfo.processInfo.arguments
        let env = ProcessInfo.processInfo.environment
        self.isDemoMode = args.contains("--demo") || env["X1E_DEMO_MODE"] == "1"
    }

    // MARK: - 电池遥测读取（IOKit + sysctl）

    func readBatteryTelemetry() -> BatteryTelemetry {
        if isDemoMode {
            return makeDemoBatteryTelemetry()
        }

        var result = BatteryTelemetry()

        // 1. 读取内核 debug.x1e_batt_limit（格式为 stop*100 + resume，如 8580）
        if let rawLimit = readSysctlInt("debug.x1e_batt_limit"), rawLimit >= 5000 {
            result.limitStopSoc = Int(rawLimit) / 100
            result.limitResumeSoc = Int(rawLimit) % 100
        }

        // 2. 通过 IOKit 读取 AppleSmartBattery 属性字典
        guard let service = matchingService(named: "AppleSmartBattery") else {
            return result
        }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsRef?.takeRetainedValue() as? [String: Any] else {
            return result
        }

        result.percent = intValue(props["CurrentCapacity"]) ?? 0
        result.voltageMv = intValue(props["Voltage"]) ?? 0
        result.instantAmperageMa = signed32IntValue(props["InstantAmperage"]) ?? 0
        result.cycleCount = intValue(props["CycleCount"]) ?? 0
        result.powerSourceKnown = boolValue(props["ExternalConnected"]) != nil
        result.externalConnected = boolValue(props["ExternalConnected"]) ?? false
        result.isCharging = boolValue(props["IsCharging"]) ?? false
        result.fullyCharged = boolValue(props["FullyCharged"]) ?? false

        if let rawCur = intValue(props["AppleRawCurrentCapacity"]) {
            result.currentCapMah = rawCur
        }
        if let rawMax = intValue(props["AppleRawMaxCapacity"]) {
            result.maxCapMah = rawMax
        }
        if let rawDesign = intValue(props["DesignCapacity"]) {
            result.designCapMah = rawDesign
        }

        if let battData = props["BatteryData"] as? [String: Any] {
            if result.percent == 0, let soc = intValue(battData["StateOfCharge"]) {
                result.percent = soc
            }
            if result.currentCapMah == 0, let rem = intValue(battData["RemainingCapacity"]) {
                result.currentCapMah = rem
            }
            if result.maxCapMah == 0, let maxC = intValue(battData["AppleRawMaxCapacity"]) {
                result.maxCapMah = maxC
            }
            if result.designCapMah == 0, let des = intValue(battData["DesignCapacity"]) {
                result.designCapMah = des
            }
            result.averageCurrentMa = signed32IntValue(battData["AverageCurrent"]) ?? result.instantAmperageMa
            if let tempRaw = intValue(battData["Temperature"]) {
                result.batteryTempC = decodeBatteryTempC(tempRaw)
            }
        }
        if result.batteryTempC == 0, let topTemp = intValue(props["Temperature"]) {
            result.batteryTempC = decodeBatteryTempC(topTemp)
        }

        if let adapter = props["AdapterDetails"] as? [String: Any] {
            result.adapterWatts = intValue(adapter["Watts"]) ?? 0
            result.adapterName = (adapter["Name"] as? String) ?? ""
        }

        // 解析预计充满与剩余放电时长（过滤 65535 未知 sentinel）
        if let ttf = intValue(props["AvgTimeToFull"]), ttf > 0, ttf < 65535 {
            result.timeToFullMin = ttf
        }
        if let tte = intValue(props["AvgTimeToEmpty"]), tte > 0, tte < 65535 {
            result.timeToEmptyMin = tte
        }

        // 解析 PowerTelemetryData（输入电压/电流/输入功率/整机负载）
        if let powerTel = props["PowerTelemetryData"] as? [String: Any] {
            if let vin = intValue(powerTel["SystemVoltageIn"]), vin > 0 {
                result.inputVoltageMv = vin
            }
            if let iin = signed32IntValue(powerTel["SystemCurrentIn"]) {
                result.inputCurrentMa = abs(iin)
            }
            if let pin = intValue(powerTel["SystemPowerIn"]), pin > 0 {
                result.inputPowerWatts = pin > 300 ? Double(pin) / 1000.0 : Double(pin)
            } else if result.inputVoltageMv > 0 && result.inputCurrentMa > 0 {
                result.inputPowerWatts = (Double(result.inputVoltageMv) * Double(result.inputCurrentMa)) / 1_000_000.0
            }
            if let load = intValue(powerTel["SystemLoad"]), load > 0 {
                result.systemLoadWatts = load > 300 ? Double(load) / 1000.0 : Double(load)
            }
        }

        if let shipData = props["ShipChargeLimitData"] as? [String: Any] {
            result.shipLimitSupported = boolValue(shipData["ShipChargeLimitSupported"]) ?? false
            result.shipLimitEnabled = boolValue(shipData["ShipChargeLimitEnabled"]) ?? false
            result.shipLimitHeld = boolValue(shipData["ShipChargeLimitCompliant"]) ?? false
            result.shipLimitPending = boolValue(shipData["ShipChargeLimitComplianceStatePending"]) ?? false
            result.shipLimitUiSoc = intValue(shipData["ShipChargeLimitUiSoc"]) ?? 0
        }

        return result
    }

    // MARK: - Yoga PLD 分路功耗、离电 GPU 节能与 CSV 扩展计数器

    func applyBatteryGPU(_ enabled: Bool) -> String {
        if isDemoMode {
            return enabled ? "离电 GPU 节能已生效（演示）" : "插电保留系统策略（演示）"
        }
        return batteryGPU.update(onBattery: enabled, read: readSysctlInt, write: writeSysctlInt)
    }

    func resetPLD() {
        pldReader = PLDReader()
    }

    /// 读取最新一帧有效 Yoga PLD 硬件分路功耗（仅在硬件时间戳递增时返回非空）
    func nextPLD() -> PLDSample? {
        if isDemoMode {
            return makeDemoPLDSample()
        }
        guard let line = readSysctlString("debug.x1e_power") else { return nil }
        return pldReader.next(line)
    }

    /// 仅在 CSV 录制时采集扩展诊断计数器（VPU 编解码、簇空闲使能、OLED 刷新率与亮度）
    func captureCounters() -> [String] {
        func field(_ line: String, _ key: String) -> String {
            let token = line.split(separator: " ").first { $0.hasPrefix(key + "=") }
            return token.flatMap { UInt64($0.dropFirst(key.count + 1)) }.map(String.init) ?? ""
        }
        if isDemoMode {
            return ["0", "1", "1", "90000", "48"]
        }
        let vpu = readSysctlString("debug.x1e_vpu_status") ?? ""
        let idle = readSysctlString("machdep.x1e_cluster_idle") ?? ""
        var result = [field(vpu, "enc"), field(vpu, "dec"), field(idle, "enabled"), "", ""]
        if let display = matchingService(named: "AppleParavirtDisplay") {
            defer { IOObjectRelease(display) }
            let hz = IORegistryEntryCreateCFProperty(display, "X1EDpuPanelMilliHz" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            let oled = IORegistryEntryCreateCFProperty(display, "X1EOledBrightness" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            result[3] = (hz as? NSNumber)?.stringValue ?? ""
            result[4] = field(oled as? String ?? "", "pct")
        }
        return result
    }

    // MARK: - 散热与 CPU/GPU 遥测读取（纯 sysctlbyname）

    func readThermalTelemetry(includeDiagnostics: Bool = true) -> ThermalTelemetry {
        if isDemoMode {
            return makeDemoThermalTelemetry()
        }

        var t = ThermalTelemetry()

        t.ecFanRpm = Int(readSysctlInt("debug.x1e_ec_fan") ?? -1)
        t.ecTempC = Int(readSysctlInt("debug.x1e_ec_temp") ?? -1)
        t.ecModeRaw = Int(readSysctlInt("debug.x1e_ec_mode") ?? -1)

        if let tsens = readSysctlString("debug.x1e_tsens") {
            parseTsens(tsens, into: &t)
        }
        if let clusters = readSysctlString("debug.x1e_cpufreq_clusters") {
            parseClusters(clusters, into: &t)
        }
        if let slumberStats = readSysctlString("debug.x1e_gpu_slumber_stats") {
            parseSlumberStats(slumberStats, into: &t)
        }

        t.cpufreqGov = Int(readSysctlInt("debug.x1e_cpufreq_gov") ?? 3)
        t.cpufreqKhz = Int(readSysctlInt("debug.x1e_cpufreq_khz") ?? 3417600)
        t.inputBoost = Int(readSysctlInt("debug.x1e_input_boost") ?? 1)
        t.ddrBwFloor = Int(readSysctlInt("debug.x1e_ddr_bw_floor") ?? 1)
        t.thermalLimitC = Int(readSysctlInt("debug.x1e_thermal_limit_c") ?? 95)
        t.gpuAnimOpp = Int(readSysctlInt("debug.x1e_gpu_anim_opp") ?? 10)
        t.gpuComputeBoost = Int(readSysctlInt("debug.x1e_gpu_compute_boost") ?? 11)
        t.gpuDcvsSwapOpp = Int(readSysctlInt("debug.x1e_gpu_dcvs_swap_opp") ?? 6)
        t.gpuDcvsTarget = Int(readSysctlInt("debug.x1e_gpu_dcvs_target") ?? 50)
        t.gpuOppLock = Int(readSysctlInt("debug.x1e_gpu_opp_lock") ?? 0)
        t.gpuSlumberMode = Int(readSysctlInt("debug.x1e_gpu_slumber") ?? 0)

        if includeDiagnostics {
            t.idle = IdleStatus(readSysctlString("machdep.x1e_idle") ?? "")
            if let raw = readSysctlString("debug.x1e_memlat_status") {
                t.memoryRequests = raw.split(separator: " ").filter {
                    $0.hasPrefix("ddr=[") || $0.hasPrefix("llcc=[")
                }.joined(separator: " ")
            }
            if let vpuRaw = readSysctlString("debug.x1e_vpu_status"), !vpuRaw.isEmpty {
                t.vpuStatusSummary = formatVpuSummary(vpuRaw)
            }
            if let thermState = readSysctlInt("debug.x1e_thermal_state") {
                t.kernelThermalState = Int(thermState)
            }
            if let usbRaw = readSysctlString("debug.x1e_usb_irq"), !usbRaw.isEmpty {
                t.usbIrqModeSummary = usbRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        t.hardwareCpuPowerMw = readHardwareCpuPowerMw()

        return t
    }

    private func formatVpuSummary(_ raw: String) -> String {
        var enc = "0"
        var dec = "0"
        var err = "0"
        var freq = ""
        for token in raw.split(separator: " ") {
            let kv = token.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "enc": enc = String(kv[1])
            case "dec": dec = String(kv[1])
            case "err", "errors": err = String(kv[1])
            case "mhz", "freq_mhz": freq = "\(kv[1])MHz"
            default: break
            }
        }
        let core = "VPU33 · 解码 \(dec) / 编码 \(enc) · \(err) 错"
        return freq.isEmpty ? core : "\(core) · \(freq)"
    }

    /// 探测内核是否暴露硬件级纯 CPU 功率（mW，不再混用 SoC 整包功率）
    func readHardwareCpuPowerMw() -> Int? {
        if let cpuMw = readSysctlInt("debug.x1e_cpu_power_mw"), cpuMw > 0 {
            return Int(cpuMw)
        }
        return nil
    }

    /// 演示模式下的模拟 12 核负载快照（与虚拟热力波形联动）
    func makeDemoCpuLoadSnapshot() -> CpuLoadSnapshot {
        let phase = Double(demoTick)
        let wave = 14.0 + 10.0 * sin(phase * 0.16) + 6.0 * cos(phase * 0.43)
        let burstCycle = demoTick % 36
        let burst: Double
        if burstCycle >= 20 && burstCycle <= 26 {
            burst = 36.0 * sin(Double(burstCycle - 20) / 6.0 * .pi)
        } else {
            burst = 0.0
        }
        let avg = min(92.0, max(3.5, wave + burst))
        let c0 = min(100, max(2, Int((avg * 1.15).rounded())))
        let c1 = min(100, max(2, Int((avg * 0.92).rounded())))
        let c2 = min(100, max(1, Int((avg * 0.85).rounded())))
        let peak = min(99.0, max(Double(c0) * 1.25, avg * 1.6))

        var snap = CpuLoadSnapshot()
        snap.valid = true
        snap.avgBusyPct = avg
        snap.peakCorePct = peak
        snap.clusterUtilPct = [c0, c1, c2]
        snap.perCorePct = (0..<12).map { idx in
            let clusterBase = Double(snap.clusterUtilPct[idx / 4])
            return min(100.0, max(1.0, clusterBase + Double((idx % 4) - 1) * 3.5))
        }
        return snap
    }

    // MARK: - 电池停充上限写入

    /// 静默通过免密 sudo 下发电池上限并自动校验回写，不弹权限窗口（用于开机恢复）
    func applyBatteryLimitSilentlyIfPermitted(_ preset: BatteryLimitPreset, completion: @escaping () -> Void) {
        if isDemoMode {
            demoBatteryLimitStop = preset.rawValue
            demoBatteryLimitResume = preset.resumeSoc
            DispatchQueue.main.async { completion() }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            _ = self.executeBatterySetViaPasswordlessSudo(preset)
            DispatchQueue.main.async { completion() }
        }
    }

    private func executeBatterySetViaPasswordlessSudo(_ preset: BatteryLimitPreset) -> (exitCode: Int32, output: String) {
        let arg = preset.cliArgument
        let first = runProcess("/usr/bin/sudo", args: ["-n", Self.batterySetToolPath, arg])
        if first.exitCode == 0 && preset != .limit100 {
            // 首次开启限充时 powerd 会监听状态变化并回写 80%，等 0.7s 核验并按需补写第二次
            Thread.sleep(forTimeInterval: 0.7)
            let currentStop = readSysctlInt("debug.x1e_batt_limit").map { Int($0) / 100 }
            if currentStop != preset.rawValue {
                _ = runProcess("/usr/bin/sudo", args: ["-n", Self.batterySetToolPath, arg])
            }
        }
        return first
    }

    /// 调用 /usr/local/bin/x1e-battery-set 设置充电上限，优先免密 sudo，失败回退原生授权弹窗。
    func applyBatteryLimit(_ preset: BatteryLimitPreset, completion: @escaping (Result<String, Error>) -> Void) {
        if isDemoMode {
            demoBatteryLimitStop = preset.rawValue
            demoBatteryLimitResume = preset.resumeSoc
            DispatchQueue.main.async { completion(.success("demo")) }
            return
        }

        let arg = preset.cliArgument
        DispatchQueue.global(qos: .userInitiated).async {
            guard FileManager.default.isExecutableFile(atPath: Self.batterySetToolPath) else {
                let err = NSError(
                    domain: "com.x1e.controlbar",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "未找到可执行文件：\(Self.batterySetToolPath)"]
                )
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }

            let sudoRes = self.executeBatterySetViaPasswordlessSudo(preset)
            if sudoRes.exitCode == 0 {
                DispatchQueue.main.async { completion(.success(sudoRes.output)) }
                return
            }

            let cmd: String
            if preset == .limit100 || preset.rawValue == 80 {
                cmd = "\(Self.batterySetToolPath) \(arg)"
            } else {
                cmd = "\(Self.batterySetToolPath) \(arg) && sleep 1 && \(Self.batterySetToolPath) \(arg)"
            }
            let script = "do shell script \"\(cmd)\" with administrator privileges"
            let osaRes = self.runProcess("/usr/bin/osascript", args: ["-e", script])
            if osaRes.exitCode == 0 {
                DispatchQueue.main.async { completion(.success(osaRes.output)) }
            } else {
                let msg = osaRes.output.isEmpty ? sudoRes.output : osaRes.output
                let err = NSError(
                    domain: "com.x1e.controlbar",
                    code: Int(osaRes.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: msg.isEmpty ? "授权取消或写入失败" : msg]
                )
                DispatchQueue.main.async { completion(.failure(err)) }
            }
        }
    }

    // MARK: - 散热静音情景预设与参数微调（均具有 CTLFLAG_ANYBODY，直接 sysctlbyname 生效）

    func applyThermalProfile(_ profile: ThermalProfilePreset) -> [String] {
        let pairs: [(String, Int32)]
        switch profile {
        case .autoQuiet, .quiet:
            pairs = AutoPerfStage.s0Quiet.sysctlPairs
        case .balanced:
            pairs = [
                ("debug.x1e_input_boost", 0),
                ("debug.x1e_ddr_bw_floor", 0),
                ("debug.x1e_gpu_opp_lock", 0),
                ("debug.x1e_gpu_anim_opp", 6),
                ("debug.x1e_gpu_compute_boost", 8),
                ("debug.x1e_gpu_dcvs_swap_opp", 4),
                ("debug.x1e_gpu_dcvs_target", 65),
                ("debug.x1e_thermal_limit_c", 85),
                ("debug.x1e_cpufreq_gov", 3)
            ]
        case .stock:
            pairs = [
                ("debug.x1e_gpu_slumber", 0),
                ("debug.x1e_input_boost", 1),
                ("debug.x1e_ddr_bw_floor", 1),
                ("debug.x1e_gpu_opp_lock", 0),
                ("debug.x1e_gpu_anim_opp", 10),
                ("debug.x1e_gpu_compute_boost", 11),
                ("debug.x1e_gpu_dcvs_swap_opp", 6),
                ("debug.x1e_gpu_dcvs_target", 50),
                ("debug.x1e_thermal_limit_c", 95),
                ("debug.x1e_cpufreq_gov", 3)
            ]
        }

        var errors = applySysctlPairs(pairs)
        if isDemoMode {
            demoEcMode = profile.pairedEcMode
            return []
        }
        if readSysctlInt("debug.x1e_ec_mode") != nil {
            if !setEcFanMode(profile.pairedEcMode) {
                errors.append("debug.x1e_ec_mode=\(profile.pairedEcMode.rawValue)")
            }
        }
        return errors
    }

    /// 切换自适应引擎档位（不改写用户当前选定的 EC 固件曲线）
    func applyAutoStage(_ stage: AutoPerfStage) -> [String] {
        applySysctlPairs(stage.sysctlPairs)
    }

    private func applySysctlPairs(_ pairs: [(String, Int32)]) -> [String] {
        var errors: [String] = []
        for (name, value) in pairs {
            if !writeSysctlInt(name, value: value) {
                errors.append("\(name)=\(value)")
            }
        }
        return errors
    }

    @discardableResult
    func setEcFanMode(_ mode: EcFanMode) -> Bool {
        if isDemoMode {
            demoEcMode = mode
            return true
        }
        return writeSysctlInt("debug.x1e_ec_mode", value: mode.rawValue)
    }

    @discardableResult
    func setSysctlInt(_ name: String, value: Int32) -> Bool {
        writeSysctlInt(name, value: value)
    }

    /// 锁定 CPU 手动频率档：必须先将 gov 切到 0 再写入目标 kHz，避免调度器回写覆盖
    func setFixedCpuFreq(khz: Int32) -> Bool {
        let okGov = writeSysctlInt("debug.x1e_cpufreq_gov", value: 0)
        let okKhz = writeSysctlInt("debug.x1e_cpufreq_khz", value: khz)
        return okGov && okKhz
    }

    // MARK: - 仿 SoundSource 四扬声器音频 DSP 与 AI 降噪麦遥测

    private static let micNsDeviceUID  = "X1EAudioMicNS-YogaSlim7x"
    private static let micRawDeviceUID = "X1EAudioDevice-YogaSlim7x"

    private func coreAudioStringProperty(objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &cfStr)
        guard status == noErr, let str = cfStr?.takeRetainedValue() as String? else { return nil }
        return str
    }

    private func coreAudioDeviceHasInput(_ deviceID: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private func coreAudioInputDevices() -> [(id: AudioObjectID, uid: String, name: String)] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = Array(repeating: AudioObjectID(0), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        var result: [(AudioObjectID, String, String)] = []
        for id in ids where coreAudioDeviceHasInput(id) {
            let uid = coreAudioStringProperty(objectID: id, selector: kAudioDevicePropertyDeviceUID) ?? ""
            let name = coreAudioStringProperty(objectID: id, selector: kAudioObjectPropertyName) ?? "未知输入设备"
            result.append((id, uid, name))
        }
        return result
    }

    func readMicInputDeviceState() -> MicInputDeviceState {
        if isDemoMode {
            return MicInputDeviceState(
                defaultDeviceName: demoMicUseNoiseReduced ? "Yoga Slim 7x Mic (Noise Reduced)" : "Yoga Slim 7x Audio",
                defaultDeviceUID: demoMicUseNoiseReduced ? Self.micNsDeviceUID : Self.micRawDeviceUID,
                hasNoiseReducedDevice: true,
                hasRawDevice: true,
                isNoiseReducedSelected: demoMicUseNoiseReduced,
                isRawSelected: !demoMicUseNoiseReduced
            )
        }
        var state = MicInputDeviceState()
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defaultID = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &defaultID) == noErr,
           defaultID != 0 {
            state.defaultDeviceUID = coreAudioStringProperty(objectID: defaultID, selector: kAudioDevicePropertyDeviceUID) ?? ""
            state.defaultDeviceName = coreAudioStringProperty(objectID: defaultID, selector: kAudioObjectPropertyName) ?? "未知输入设备"
        }
        let inputs = coreAudioInputDevices()
        for dev in inputs {
            let isNs = (dev.uid == Self.micNsDeviceUID) || dev.name.contains("Noise Reduced")
            let isRaw = (dev.uid == Self.micRawDeviceUID) || (dev.name == "Yoga Slim 7x Audio")
            if isNs {
                state.hasNoiseReducedDevice = true
                if dev.id == defaultID { state.isNoiseReducedSelected = true }
            } else if isRaw {
                state.hasRawDevice = true
                if dev.id == defaultID { state.isRawSelected = true }
            }
        }
        return state
    }

    /// 原生 CoreAudio 一键切换系统默认输入设备（AI 降噪麦 <-> 原始双麦）
    @discardableResult
    func setDefaultInputDevice(useNoiseReduced: Bool) -> Bool {
        if isDemoMode {
            demoMicUseNoiseReduced = useNoiseReduced
            return true
        }
        let inputs = coreAudioInputDevices()
        let target = inputs.first { dev in
            if useNoiseReduced {
                return dev.uid == Self.micNsDeviceUID || dev.name.contains("Noise Reduced")
            } else {
                return dev.uid == Self.micRawDeviceUID || dev.name == "Yoga Slim 7x Audio"
            }
        }
        guard var targetID = target?.id else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &targetID
        )
        return status == noErr
    }

    func readAudioDspTelemetry(preserveConfig: AudioStudioConfig? = nil) -> AudioDspTelemetry {
        var tel = AudioDspTelemetry()
        tel.customPresets = AudioConfigStore.shared.loadCustomPresets()
        tel.micDevice = readMicInputDeviceState()
        if isDemoMode {
            tel.isAvailable = true
            tel.config = preserveConfig ?? AudioDspPreset.macbook.defaultConfig
            tel.hardware = AudioHardwareStatus(
                available: true,
                out4ch: true,
                halClients: 1,
                activeAmps: 4,
                wooferPaDb: 3.0,
                tweeterPaDb: 0.0,
                rawStatus: "demo out4ch=1 pa_w=0x0c(+3.0dB) pa_t=0x0e(+0.0dB)"
            )
            tel.micStatus = MicRuntimeStatus(active: true, vad: 0.78, nrDb: 28.4, blocks: 1240, mixMode: tel.config.micMixMode)
            return tel
        }

        let hw = AudioHardwareStatus.parse(rawStatus: readSysctlString("debug.x1e_audio_status") ?? "")
        tel.hardware = hw
        tel.micStatus = AudioConfigStore.shared.loadMicStatus()
        if let keep = preserveConfig {
            tel.config = keep
            tel.activeConfigPath = AudioConfigStore.userConfigPath
        } else {
            let loaded = AudioConfigStore.shared.loadConfig()
            tel.config = loaded.config
            tel.activeConfigPath = loaded.path
        }
        tel.isAvailable = hw.available || FileManager.default.fileExists(atPath: AudioConfigStore.userConfigPath)
            || FileManager.default.fileExists(atPath: AudioConfigStore.systemConfigPath)
        return tel
    }

    // MARK: - 实时网络速率采集（零子进程 BSD 原生计数）

    func resetNetworkMonitor() {
        networkMonitor.reset()
    }

    func readNetworkTelemetry(includeAddressDetail: Bool = true) -> NetworkTelemetry {
        if isDemoMode {
            return makeDemoNetworkTelemetry()
        }
        return networkMonitor.sampleSystem(includeAddressDetail: includeAddressDetail)
    }

    // MARK: - 诊断快照导出

    func buildDiagnosticSnapshot(
        strategy: ControlStrategy,
        policyNote: String,
        battery b: BatteryTelemetry,
        thermal t: ThermalTelemetry,
        power: CpuPowerSnapshot,
        powerStats: PowerWindowStats,
        autoModeNote: String = "关闭",
        ecAssistNote: String = "待命",
        cpuSnapshot: CpuLoadSnapshot? = nil,
        network: NetworkTelemetry? = nil,
        systemOverview: SystemOverviewSnapshot? = nil
    ) -> String {
        let formatter = ISO8601DateFormatter()
        let ts = formatter.string(from: Date())
        let tsensStr = isDemoMode ? "demo_simulated" : (readSysctlString("debug.x1e_tsens") ?? "-")
        let clustersStr = isDemoMode ? "demo_simulated" : (readSysctlString("debug.x1e_cpufreq_clusters") ?? "-")
        let slumberStr = isDemoMode ? "demo_simulated" : (readSysctlString("debug.x1e_gpu_slumber_stats") ?? "-")
        let memlatStr = isDemoMode ? t.memoryRequests : (readSysctlString("debug.x1e_memlat_status") ?? "-")
        let rawBattLimit = isDemoMode ? Int32(b.limitStopSoc * 100 + b.limitResumeSoc) : (readSysctlInt("debug.x1e_batt_limit") ?? -1)
        let ecModeDesc = EcFanMode(rawValue: Int32(t.ecModeRaw))?.shortLabel ?? "\(t.ecModeRaw)"
        let cpuLoadLine: String
        if let snap = cpuSnapshot, snap.valid {
            cpuLoadLine = String(
                format: "整机 %.1f%% · 峰值单核 %.1f%% (三簇 %d%%|%d%%|%d%%)",
                snap.avgBusyPct, snap.peakCorePct,
                snap.clusterUtilPct[0], snap.clusterUtilPct[1], snap.clusterUtilPct[2]
            )
        } else {
            cpuLoadLine = "-"
        }
        let sysSourceTag = power.displayPld.map { "PLD \($0.window)" } ?? "电池放电"
        let sysBattLine = power.batterySystemWatts.map { String(format: "%.2f W", $0) } ?? "不适用（外接电源且无 PLD）"
        let usbLine: String
        if let pld = power.displayPld {
            let usbIn = pld.usbIn >= 0 ? String(format: "%.2f W", Double(pld.usbIn) / 1000.0) : "-"
            let usbOut = pld.usbOut >= 0 ? String(format: "%.2f W", Double(pld.usbOut) / 1000.0) : "-"
            usbLine = "USB 输入 \(usbIn) | USB 输出 \(usbOut) | stamp=\(pld.stamp)"
        } else {
            usbLine = "无有效 PLD 帧"
        }

        let audioHw = AudioHardwareStatus.parse(rawStatus: isDemoMode ? "demo out4ch=1 pa_w=0x0c(+3.0dB) pa_t=0x0e(+0.0dB)" : (readSysctlString("debug.x1e_audio_status") ?? ""))
        let audioCfg = AudioConfigStore.shared.loadConfig().config
        let micDev = readMicInputDeviceState()

        let netSummary: String
        if let n = network {
            let ifaceLabel = n.isConnected ? (n.activeInterface.isEmpty ? "活跃物理口" : n.activeInterface) : "无连接"
            netSummary = "接口=\(ifaceLabel) | 实时下行=\(NetworkSpeedFormatter.detailedRate(n.rxBytesPerSec)) 实时上行=\(NetworkSpeedFormatter.detailedRate(n.txBytesPerSec)) | 开机累计 ↓\(NetworkSpeedFormatter.totalBytes(n.totalRxBytes)) ↑\(NetworkSpeedFormatter.totalBytes(n.totalTxBytes))"
        } else {
            netSummary = "-"
        }

        let sysSummary: String
        if let sys = systemOverview {
            let memUsed = SystemMetricsFormatter.formatBytes(sys.memory.usedBytes)
            let memTotal = SystemMetricsFormatter.formatBytes(sys.memory.totalBytes)
            let loadDesc = sys.cpu.loadValid
                ? String(format: "%.2f / %.2f / %.2f", sys.cpu.loadAvg1, sys.cpu.loadAvg5, sys.cpu.loadAvg15)
                : "-"
            let diskDesc = sys.storage.valid
                ? "\(SystemMetricsFormatter.formatBytes(sys.storage.usedBytes, decimalUnit: true)) / \(SystemMetricsFormatter.formatBytes(sys.storage.totalBytes, decimalUnit: true))"
                : "-"
            sysSummary = """
            系统与运行: \(sys.osVersionSummary) (XNU \(sys.kernelRelease)) | 运行 \(SystemMetricsFormatter.formatUptime(sys.uptimeSeconds))
            内存与压力: \(memUsed) / \(memTotal) (\(String(format: "%.0f%%", sys.memory.usedPercent))) | 压力 \(sys.memory.pressure.label) | Swap \(SystemMetricsFormatter.formatBytes(sys.memory.swapUsedBytes))
            系统负载: \(loadDesc) | 显示 \(sys.display.summaryText) | 存储 \(diskDesc)
            Wave1 硬件: VPU=\(t.vpuStatusSummary.isEmpty ? "-" : t.vpuStatusSummary) | 热压=\(t.kernelThermalState) | USB=\(t.usbIrqModeSummary.isEmpty ? "-" : t.usbIrqModeSummary)
            """
        } else {
            sysSummary = "Wave1 硬件: VPU=\(t.vpuStatusSummary.isEmpty ? "-" : t.vpuStatusSummary) | 热压=\(t.kernelThermalState)"
        }

        return """
        === X1EControlBar v2.0.0 诊断快照 (\(ts)) ===
        [系统总览]
        \(sysSummary)

        [策略与功耗概览]
        当前策略: \(strategy.shortTitle) (\(policyNote))
        功率来源: \(power.source.rawValue)\(power.pldHeld ? "（短保持帧）" : "")\(power.batteryClamped ? "（已按整机功耗自校验）" : "")
        当前 CPU 功率: \(String(format: "%.2f", power.totalWatts)) W (动态 \(String(format: "%.2f", power.dynamicWatts)) W + 静态 \(String(format: "%.2f", power.staticWatts)) W)
        三簇功率分解: c0 \(String(format: "%.2f", power.clusterWatts[0])) W | c1 \(String(format: "%.2f", power.clusterWatts[1])) W | c2 \(String(format: "%.2f", power.clusterWatts[2])) W
        窗口统计: 均值 \(String(format: "%.2f", powerStats.averageWatts)) W | 峰值 \(String(format: "%.2f", powerStats.peakWatts)) W | 样本数 \(powerStats.sampleCount)
        整机参考 (\(sysSourceTag)): \(sysBattLine) | \(usbLine)
        PSCI 空闲态: \(t.idle.state) \(t.idle.status) ok=\(t.idle.ok) err=\(t.idle.errors)

        [电池状态]
        电量: \(b.percent)% (\(b.currentCapMah)/\(b.maxCapMah) mAh, 设计 \(b.designCapMah) mAh, 健康 \(b.healthPercent)%, 循环 \(b.cycleCount))
        供电与电流: \(b.stateLabel) | 电流 \(b.instantAmperageMa) mA | 电压 \(b.voltageMv) mV | 功率 \(String(format: "%.2f", b.powerWatts)) W | 电池温度 \(String(format: "%.1f", b.batteryTempC)) °C
        适配器: \(b.externalConnected ? "\(b.adapterWatts)W \(b.adapterName)" : "未连接")
        硬件阈值 sysctl debug.x1e_batt_limit: \(rawBattLimit) (停充 \(b.limitStopSoc)% / 回充 \(b.limitResumeSoc)%)
        ShipChargeLimitData: supported=\(b.shipLimitSupported) enabled=\(b.shipLimitEnabled) held=\(b.shipLimitHeld) pending=\(b.shipLimitPending) uiSoc=\(b.shipLimitUiSoc)

        [散热与功耗调校]
        自适应引擎: \(autoModeNote) | 实时CPU负载: \(cpuLoadLine)
        EC 协同控制: \(ecAssistNote)
        EC 风扇转速 (debug.x1e_ec_fan): \(t.ecFanRpm) RPM | EC 模式 (debug.x1e_ec_mode): \(ecModeDesc) | EC 主板温度 ec0 (debug.x1e_ec_temp): \(t.ecTempC) °C
        温度遥测 (debug.x1e_tsens): \(tsensStr)
        CPU 频点 (debug.x1e_cpufreq_clusters): \(clustersStr)
        GPU 状态 (debug.x1e_gpu_slumber_stats): \(slumberStr)
        内存带宽 (debug.x1e_memlat_status): \(memlatStr)
        调校参数: gov=\(t.cpufreqGov) khz=\(t.cpufreqKhz) input_boost=\(t.inputBoost) ddr_bw_floor=\(t.ddrBwFloor) thermal_limit_c=\(t.thermalLimitC)
        GPU 参数: slumber=\(t.gpuSlumberMode) opp_lock=\(t.gpuOppLock) anim_opp=\(t.gpuAnimOpp) compute_boost=\(t.gpuComputeBoost) swap_opp=\(t.gpuDcvsSwapOpp) dcvs_target=\(t.gpuDcvsTarget)

        [仿 SoundSource 四扬声器音频 DSP & AI 降噪麦]
        当前预设: \(audioCfg.activePreset.title) (\(audioCfg.preset)) | Bypass=\(audioCfg.bypass) | 映射=\(audioCfg.channelMap) | solo=\(audioCfg.soloChannel)
        声学参数: 分频=\(Int(audioCfg.crossoverHz))Hz 高通=\(Int(audioCfg.wooferHpfHz))Hz 低音=\(String(format: "%+.1fdB", audioCfg.wooferGainDb)) 高音=\(String(format: "%+.1fdB", audioCfg.tweeterGainDb)) 声场=\(String(format: "%.2f", audioCfg.stereoWidth)) 虚拟低音=\(String(format: "%.2f", audioCfg.bassHarmMix))
        麦克风降噪: 默认输入=\(micDev.defaultDeviceName) | RNNoise=\(audioCfg.micNsEnable) (\(Int((audioCfg.micNsStrength * 100).rounded()))%) | 增益=\(String(format: "%+.1fdB", audioCfg.micGainDb)) | VAD门限=\(audioCfg.micVadGate) | 全局静音=\(audioCfg.micMute) | 双麦=\(audioCfg.micMixMode.rawValue)
        硬件状态: out4ch=\(audioHw.out4ch) WSA8845=\(audioHw.activeAmps)/4 \(audioHw.paSummaryText)
        内核原文: \(audioHw.rawStatus.isEmpty ? "-" : audioHw.rawStatus)

        [实时网络速率]
        \(netSummary)
        """
    }

    // MARK: - 演示模式虚拟遥测（仅 --demo / X1E_DEMO_MODE=1 时运行）

    private func makeDemoNetworkTelemetry() -> NetworkTelemetry {
        let phase = demoTick % 12
        let rxBps: Double
        let txBps: Double
        if phase < 3 {
            rxBps = 2_450_000 + Double(phase) * 140_000
            txBps = 185_000 + Double(phase) * 12_000
        } else if phase < 8 {
            rxBps = 3_120_000 + Double(phase) * 160_000
            txBps = 152_000 + Double(phase) * 16_000
        } else {
            rxBps = 4_850_000 + Double(phase % 3) * 420_000
            txBps = 248_000 + Double(phase % 3) * 35_000
        }
        demoNetRxTotal &+= UInt64(rxBps)
        demoNetTxTotal &+= UInt64(txBps)
        demoNetRxHistory.append(rxBps)
        demoNetTxHistory.append(txBps)
        if demoNetRxHistory.count > NetworkSpeedMonitor.maxHistoryPoints {
            demoNetRxHistory.removeFirst(demoNetRxHistory.count - NetworkSpeedMonitor.maxHistoryPoints)
        }
        if demoNetTxHistory.count > NetworkSpeedMonitor.maxHistoryPoints {
            demoNetTxHistory.removeFirst(demoNetTxHistory.count - NetworkSpeedMonitor.maxHistoryPoints)
        }
        return NetworkTelemetry(
            rxBytesPerSec: rxBps,
            txBytesPerSec: txBps,
            totalRxBytes: demoNetRxTotal,
            totalTxBytes: demoNetTxTotal,
            activeInterface: "en0",
            isConnected: true,
            hasValidDelta: true,
            primaryKind: .wifi,
            primaryIPv4: "192.168.1.226",
            totalRxPackets: 1_284_310 + UInt64(demoTick * 92),
            totalTxPackets: 402_118 + UInt64(demoTick * 31),
            totalErrors: 0,
            rxHistory: demoNetRxHistory,
            txHistory: demoNetTxHistory
        )
    }

    private func makeDemoPLDSample() -> PLDSample {
        demoPldStamp &+= 19_200_000
        let snap = makeDemoCpuLoadSnapshot()
        let baseMw = 180.0
        let c0Mw = Int((baseMw + Double(snap.clusterUtilPct[0]) * 38.0).rounded())
        let c1Mw = Int((baseMw + Double(snap.clusterUtilPct[1]) * 30.0).rounded())
        let c2Mw = Int((baseMw + Double(snap.clusterUtilPct[2]) * 26.0).rounded())
        let cpuMw = c0Mw + c1Mw + c2Mw
        let nonCpuMw = 3150 + Int(sin(Double(demoTick) * 0.2) * 180.0)
        let sysMw = cpuMw + nonCpuMw
        let usbInMw = demoExternalConnected ? (sysMw + 8200) : 0
        return PLDSample(
            stamp: demoPldStamp,
            window: "ms1000",
            clusters: [c0Mw, c1Mw, c2Mw],
            gpuRaw: 420,
            usbIn: usbInMw,
            usbOut: 0,
            system: sysMw
        )
    }

    private func makeDemoBatteryTelemetry() -> BatteryTelemetry {
        var b = BatteryTelemetry()
        b.percent = 83
        b.designCapMah = 9070
        b.maxCapMah = 8910
        b.currentCapMah = 7395
        b.cycleCount = 38
        b.voltageMv = 8140
        b.batteryTempC = 30.4
        b.powerSourceKnown = true
        b.externalConnected = demoExternalConnected
        b.isCharging = false
        b.fullyCharged = false
        b.adapterWatts = demoExternalConnected ? 65 : 0
        b.adapterName = demoExternalConnected ? "65W USB-C Power Adapter" : ""
        b.inputVoltageMv = demoExternalConnected ? 20_000 : 0
        b.inputCurrentMa = demoExternalConnected ? 280 : 0
        b.inputPowerWatts = demoExternalConnected ? 5.6 : 0
        b.timeToFullMin = demoExternalConnected ? -1 : -1
        b.timeToEmptyMin = demoExternalConnected ? -1 : 515
        b.limitStopSoc = demoBatteryLimitStop
        b.limitResumeSoc = demoBatteryLimitResume
        b.shipLimitSupported = true
        b.shipLimitEnabled = demoBatteryLimitStop < 100
        b.shipLimitHeld = demoExternalConnected && demoBatteryLimitStop <= 85
        b.shipLimitPending = false
        b.shipLimitUiSoc = demoBatteryLimitStop < 100 ? demoBatteryLimitStop : 0

        let cpuSnap = makeDemoCpuLoadSnapshot()
        let estSysW = 3.2 + (cpuSnap.avgBusyPct / 100.0) * 12.0
        b.instantAmperageMa = demoExternalConnected ? 0 : -Int((estSysW * 1_000_000.0) / Double(b.voltageMv))
        b.averageCurrentMa = b.instantAmperageMa
        return b
    }

    private func makeDemoThermalTelemetry() -> ThermalTelemetry {
        demoTick += 1
        let snap = makeDemoCpuLoadSnapshot()
        let activeMhz: Int
        if demoCpuGov == 0 {
            activeMhz = demoCpuKhz / 1000
        } else {
            activeMhz = min(3418, max(710, 998 + Int(snap.avgBusyPct * 22.0)))
        }

        let heatInput = (snap.avgBusyPct / 100.0) * (Double(activeMhz) / 3418.0) * 1.4
        if demoEcMode == .performance {
            demoFanRpm = 3800
            demoEcTempC = max(41.0, demoEcTempC - 0.9 + heatInput * 0.25)
        } else if demoEcMode == .balanced {
            demoFanRpm = demoEcTempC >= 43.0 ? 2500 : 0
            demoEcTempC = max(42.0, min(58.0, demoEcTempC + (heatInput - 0.55)))
        } else {
            if demoFanRpm == 0 && demoEcTempC >= 55.0 {
                demoFanRpm = 1900
            } else if demoFanRpm > 0 && demoEcTempC <= 46.0 {
                demoFanRpm = 0
            }
            let cool = demoFanRpm > 0 ? 0.55 : 0.18
            demoEcTempC = max(42.0, min(62.0, demoEcTempC + (heatInput - cool)))
        }
        demoSocTempC = max(43.0, min(86.0, demoEcTempC + 4.5 + snap.avgBusyPct * 0.30))

        var t = ThermalTelemetry()
        t.ecFanRpm = demoFanRpm
        t.ecTempC = Int(demoEcTempC.rounded())
        t.ecModeRaw = Int(demoEcMode.rawValue)
        t.tsensValid = true
        t.maxTempC = demoSocTempC
        t.c0TempC = demoSocTempC
        t.c1TempC = max(38.0, demoSocTempC - 1.4)
        t.c2TempC = max(38.0, demoSocTempC - 2.1)
        t.gpuTempC = max(36.0, demoSocTempC - 6.5)
        t.nspTempC = max(35.0, demoSocTempC - 8.0)
        t.c0Mhz = activeMhz
        t.c1Mhz = demoCpuGov == 0 ? activeMhz : max(710, activeMhz - 260)
        t.c2Mhz = demoCpuGov == 0 ? activeMhz : max(710, activeMhz - 480)
        t.c0UtilPct = snap.clusterUtilPct[0]
        t.c1UtilPct = snap.clusterUtilPct[1]
        t.c2UtilPct = snap.clusterUtilPct[2]
        t.gpuCurMhz = demoGpuSlumber > 0 ? 315 : 680
        t.gpuSlumberMode = demoGpuSlumber
        t.gpuSlumbering = demoGpuSlumber > 0 && snap.avgBusyPct < 30
        t.gpuGxPowered = !t.gpuSlumbering
        t.cpufreqGov = demoCpuGov
        t.cpufreqKhz = demoCpuKhz
        t.inputBoost = demoInputBoost
        t.ddrBwFloor = demoDdrFloor
        t.thermalLimitC = demoThermalLimitC
        t.gpuAnimOpp = demoGpuAnimOpp
        t.gpuComputeBoost = demoGpuComputeBoost
        t.gpuDcvsSwapOpp = demoGpuDcvsSwapOpp
        t.gpuDcvsTarget = demoGpuDcvsTarget
        t.gpuOppLock = demoGpuOppLock
        t.idle = IdleStatus("enabled=1 state=0x4 fallback=0 ok=\(14200 + demoTick * 38) err=0")
        t.memoryRequests = "ddr=[3192,1555,1555] llcc=[1066,806,806]"
        t.vpuStatusSummary = "VPU33 · H264 / HEVC / AV1 · 0 错"
        t.kernelThermalState = 0
        t.usbIrqModeSummary = "USB Hybrid SPI 已激活"
        return t
    }

    // MARK: - 私有底层工具方法

    private func matchingService(named name: String) -> io_service_t? {
        guard let matching = IOServiceMatching(name) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        return service == 0 ? nil : service
    }

    private func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber {
            return n.intValue
        }
        return nil
    }

    /// 兼容内核通过 32 位 OSNumber 发布的补码负数（如放电电流 -1200 以 0xFFFFFB50 存出）
    private func signed32IntValue(_ any: Any?) -> Int? {
        guard let n = any as? NSNumber else { return nil }
        return Int(Int32(truncatingIfNeeded: n.int64Value))
    }

    private func boolValue(_ any: Any?) -> Bool? {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        return nil
    }

    /// 兼容 0.01°C（如 2915 -> 29.15°C）与 0.01K（如 30230 -> 29.15°C）两种量纲
    private func decodeBatteryTempC(_ raw: Int) -> Double {
        if raw > 20000 {
            return Double(raw - 27315) / 100.0
        }
        return Double(raw) / 100.0
    }

    private func readSysctlInt(_ name: String) -> Int32? {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = sysctlbyname(name, &val, &size, nil, 0)
        return rc == 0 ? val : nil
    }

    private func writeSysctlInt(_ name: String, value: Int32) -> Bool {
        if isDemoMode {
            switch name {
            case "debug.x1e_cpufreq_gov": demoCpuGov = Int(value)
            case "debug.x1e_cpufreq_khz": demoCpuKhz = Int(value)
            case "debug.x1e_input_boost": demoInputBoost = Int(value)
            case "debug.x1e_ddr_bw_floor": demoDdrFloor = Int(value)
            case "debug.x1e_thermal_limit_c": demoThermalLimitC = Int(value)
            case "debug.x1e_gpu_slumber": demoGpuSlumber = Int(value)
            case "debug.x1e_gpu_anim_opp": demoGpuAnimOpp = Int(value)
            case "debug.x1e_gpu_compute_boost": demoGpuComputeBoost = Int(value)
            case "debug.x1e_gpu_dcvs_swap_opp": demoGpuDcvsSwapOpp = Int(value)
            case "debug.x1e_gpu_dcvs_target": demoGpuDcvsTarget = Int(value)
            case "debug.x1e_gpu_opp_lock": demoGpuOppLock = Int(value)
            case "debug.x1e_ec_mode":
                if let m = EcFanMode(rawValue: value) { demoEcMode = m }
            default: break
            }
            return true
        }
        var v = value
        let size = MemoryLayout<Int32>.size
        return sysctlbyname(name, nil, nil, &v, size) == 0
    }

    private func readSysctlString(_ name: String) -> String? {
        // 动态计数字符串在两次调用之间长度可能增长，改为固定 4096B 缓冲区一次原子读取并校验末尾 NUL
        var size = 4096
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        guard size > 0, size <= buf.count, buf[size - 1] == 0 else { return nil }
        return String(cString: buf)
    }

    private func parseTsens(_ raw: String, into t: inout ThermalTelemetry) {
        for token in raw.split(separator: " ") {
            let kv = token.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0]
            let valStr = String(kv[1]).replacingOccurrences(of: "C", with: "")
            switch key {
            case "max": t.maxTempC = Double(valStr) ?? t.maxTempC
            case "c0": t.c0TempC = Double(valStr) ?? t.c0TempC
            case "c1": t.c1TempC = Double(valStr) ?? t.c1TempC
            case "c2": t.c2TempC = Double(valStr) ?? t.c2TempC
            case "gpu": t.gpuTempC = Double(valStr) ?? t.gpuTempC
            case "nsp": t.nspTempC = Double(valStr) ?? t.nspTempC
            case "thr": t.thermalThrottleState = Int(valStr) ?? t.thermalThrottleState
            case "valid": t.tsensValid = (valStr == "1")
            default: break
            }
        }
    }

    private func parseClusters(_ raw: String, into t: inout ThermalTelemetry) {
        for token in raw.split(separator: " ") {
            let kv = token.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0]
            let val = String(kv[1])
            if key == "c0" || key == "c1" || key == "c2" {
                let (mhz, pct) = parseClusterMetric(val)
                if key == "c0" { t.c0Mhz = mhz; t.c0UtilPct = pct }
                else if key == "c1" { t.c1Mhz = mhz; t.c1UtilPct = pct }
                else { t.c2Mhz = mhz; t.c2UtilPct = pct }
            }
        }
    }

    private func parseClusterMetric(_ token: String) -> (Int, Int) {
        guard let khzRange = token.range(of: "kHz("),
              let pctEnd = token.range(of: "%)") else { return (0, 0) }
        let khz = Int(token[..<khzRange.lowerBound]) ?? 0
        let pct = Int(token[khzRange.upperBound..<pctEnd.lowerBound]) ?? 0
        return (khz / 1000, pct)
    }

    private func parseSlumberStats(_ raw: String, into t: inout ThermalTelemetry) {
        for token in raw.split(separator: " ") {
            let kv = token.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "mode": t.gpuSlumberMode = Int(kv[1]) ?? t.gpuSlumberMode
            case "slumber": t.gpuSlumbering = (kv[1] == "1")
            case "gx": t.gpuGxPowered = (kv[1] == "1")
            case "entries": t.gpuSlumberEntries = UInt64(kv[1]) ?? t.gpuSlumberEntries
            case "cur_mhz": t.gpuCurMhz = Int(kv[1]) ?? t.gpuCurMhz
            default: break
            }
        }
    }

    private func runProcess(_ path: String, args: [String]) -> (exitCode: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return (-1, error.localizedDescription)
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (proc.terminationStatus, str)
    }
}
